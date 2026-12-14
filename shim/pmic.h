#pragma once
#include <stdint.h>

/* Hardware button bitmasks returned by pmic_read_keys(). */
#define PMIC_KEY_POWER		(1u << 0)
#define PMIC_KEY_VOL_DOWN	(1u << 1)
#define PMIC_KEY_VOL_UP		(1u << 2)

/* Minimum safe battery voltage (mV) before booting XNU. */
#define PMIC_BATTERY_MIN_MV	3600u

/* PM6150 PON_SOFT_RB_SPARE (SID 0, 0x88f) bits [7:1]. */
#define PMIC_PON_REASON_NORMAL		0x00u
#define PMIC_PON_REASON_BOOTLOADER	0x02u

struct pmic_battery {
	int valid;
	uint32_t mv;
	int32_t ma;		/* positive = charging, negative = discharging */
	int current_valid;
	int external;		/* USB/external power detected */
	int charging;
	int full;
	uint32_t est_pct;
};

uint32_t pmic_read_keys(void);
uint32_t pmic_estimate_pct(uint32_t mv);
int pmic_read_battery(struct pmic_battery *out);
int pmic_battery_safe(const struct pmic_battery *b);
int pmic_reboot_reason_set(uint8_t reason);
