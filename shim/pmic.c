/*
 * Pixel 4a (sunfish) PM6150 (SID 0) & PM6150L (SID 4) helpers over SPMI.
 *
 * Register map verified against XNU patches 0060/0062/0126/0128:
 *   - PON_INT_RT_STS (SID 0, 0x0810): bit 0 = KPDPWR (Power), bit 1 = RESIN (Vol-)
 *   - PM6150L GPIO2 INT_RT_STS (SID 4, 0xc110): bit 0 active low = Vol+
 *   - QG Fuel Gauge (SID 0, 0x48xx): type 0x0d, subtype 3/4, present & 1,
 *     VBAT 0x48c0..0x48c1 (194.637 uV/LSB), IBAT 0x48c2..0x48c3
 *   - SCHG Charger (SID 0, 0x10xx..0x13xx): USBIN 0x1310, PATH 0x110b, CHGR 0x1006/7/d
 */
#include "pmic.h"
#include "spmi.h"

#define PON_INT_RT_STS		0x0810u
#define PON_SOFT_RB_SPARE	0x088fu
#define GPIO_VOL_UP_SID		4u
#define GPIO_VOL_UP_RT		0xc110u

#define QG_TYPE			0x4804u
#define QG_SUBTYPE		0x4805u
#define QG_STATUS1		0x4808u
#define QG_VBAT_LSB		0x48c0u
#define QG_IBAT_LSB		0x48c2u

#define SCHG_CHGR_STATUS	0x1006u
#define SCHG_ERR_STATUS		0x1007u
#define SCHG_TEMP_STATUS	0x100du
#define SCHG_PATH_STATUS	0x110bu
#define SCHG_USBIN_STATUS	0x1310u

static int read_word_consistent(uint32_t addr, uint16_t *out)
{
	uint16_t prev = 0;
	for (unsigned attempt = 0; attempt < 4; attempt++) {
		uint8_t lo = 0, hi = 0;
		if (spmi_read(0, addr, &lo) || spmi_read(0, addr + 1u, &hi))
			return -1;
		uint16_t val = (uint16_t)((uint16_t)lo | ((uint16_t)hi << 8));
		if (attempt > 0 && val == prev) {
			*out = val;
			return 0;
		}
		prev = val;
	}
	return -1;
}

uint32_t pmic_read_keys(void)
{
	uint32_t mask = 0;
	uint8_t pon = 0, gpio = 0;
	if (spmi_read(0, PON_INT_RT_STS, &pon) == 0) {
		if (pon & 0x01u)
			mask |= PMIC_KEY_POWER;
		if (pon & 0x02u)
			mask |= PMIC_KEY_VOL_DOWN;
	}
	if (spmi_read(GPIO_VOL_UP_SID, GPIO_VOL_UP_RT, &gpio) == 0) {
		if ((gpio & 0x01u) == 0)
			mask |= PMIC_KEY_VOL_UP;
	}
	return mask;
}

uint32_t pmic_estimate_pct(uint32_t mv)
{
	static const uint32_t volts[] = {
		3400u, 3500u, 3600u, 3700u, 3800u,
		3900u, 4000u, 4100u, 4200u, 4350u
	};
	static const uint32_t soc[] = {
		1u, 5u, 10u, 20u, 40u,
		60u, 75u, 85u, 93u, 100u
	};
	const unsigned n = (unsigned)(sizeof(volts) / sizeof(volts[0]));
	if (mv <= volts[0])
		return soc[0];
	for (unsigned i = 1; i < n; i++) {
		if (mv < volts[i]) {
			return soc[i - 1] +
			       (mv - volts[i - 1]) * (soc[i] - soc[i - 1]) /
				       (volts[i] - volts[i - 1]);
		}
	}
	return 100u;
}

int pmic_battery_safe(const struct pmic_battery *b)
{
	return b && b->valid && b->mv >= PMIC_BATTERY_MIN_MV;
}

int pmic_read_battery(struct pmic_battery *out)
{
	if (!out)
		return -1;
	out->valid = 0;
	out->mv = 0;
	out->ma = 0;
	out->current_valid = 0;
	out->external = 0;
	out->charging = 0;
	out->full = 0;
	out->est_pct = 0;

	uint8_t type = 0, present = 0;
	uint16_t raw_v = 0;
	if (spmi_read(0, QG_TYPE, &type) || type != 0x0du)
		return -1;
	if (spmi_read(0, QG_STATUS1, &present) || (present & 0x01u) == 0)
		return -1;
	if (read_word_consistent(QG_VBAT_LSB, &raw_v) || raw_v == 0x8000u)
		return -1;

	uint32_t mv = (uint32_t)(((uint64_t)raw_v * 194637ULL) / 1000000ULL);
	if (mv < 2800u || mv > 4600u)
		return -1;

	out->valid = 1;
	out->mv = mv;
	out->est_pct = pmic_estimate_pct(mv);

	uint8_t subtype = 0;
	uint16_t raw_i = 0;
	if (spmi_read(0, QG_SUBTYPE, &subtype) == 0 &&
	    (subtype == 3u || subtype == 4u) &&
	    read_word_consistent(QG_IBAT_LSB, &raw_i) == 0 &&
	    raw_i != 0x8000u) {
		int32_t sraw = (raw_i & 0x8000u) ? (int32_t)raw_i - 65536 : (int32_t)raw_i;
		int64_t scale = (subtype == 3u) ? 152588LL : 305176LL;
		out->ma = (int32_t)(-((int64_t)sraw * scale) / 1000000LL);
		out->current_valid = 1;
	}

	uint8_t usb = 0, path = 0, chg = 0, err = 0, temp = 0;
	if (spmi_read(0, SCHG_USBIN_STATUS, &usb) == 0 &&
	    spmi_read(0, SCHG_PATH_STATUS, &path) == 0 &&
	    spmi_read(0, SCHG_CHGR_STATUS, &chg) == 0 &&
	    spmi_read(0, SCHG_ERR_STATUS, &err) == 0 &&
	    spmi_read(0, SCHG_TEMP_STATUS, &temp) == 0) {
		int external = (usb & 0x10u) != 0;
		int capable = external && (path & 0x10u) && (path & 0x01u) && !(path & 0x40u);
		unsigned state = chg & 0x07u;
		out->external = external;
		out->charging = capable && state >= 1u && state <= 4u &&
				!(err & 0x02u) && !(temp & 0x0cu);
		out->full = external && state == 5u && !(err & 0x02u);
		if (out->full)
			out->est_pct = 100u;
	}
	return 0;
}

int pmic_reboot_reason_set(uint8_t reason)
{
	uint8_t v = 0;
	int rc = spmi_read(0, PON_SOFT_RB_SPARE, &v);
	if (rc)
		return rc;
	uint8_t next = (uint8_t)((v & 0x01u) | ((reason & 0x7fu) << 1));
	return spmi_write(0, PON_SOFT_RB_SPARE, next);
}
