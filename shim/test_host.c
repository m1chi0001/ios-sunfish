/*
 * Host unit tests for Pixel 4a (sunfish) bootloader logic:
 *   - cmdline_apply() and 16-byte ramlog tail preservation
 *   - pmic_read_keys(), pmic_read_battery(), pmic_battery_safe()
 *   - menu item metadata, boot-args overrides, and wrap-around navigation
 *
 * Build & run on host:
 *   cc -Wall -Wextra -Werror -DSHIM_HOST_TEST -Ishim \
 *      shim/test_host.c shim/cmdline.c shim/pmic.c shim/menu.c -o /tmp/test_host
 *   /tmp/test_host
 */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "cmdline.h"
#include "menu.h"
#include "pmic.h"
#include "spmi.h"

/* --- Mock SPMI register store --- */
struct mock_reg {
	uint32_t sid;
	uint32_t addr;
	uint8_t val;
	int fail;
};

static struct mock_reg mock_regs[64];
static unsigned mock_count;

static void mock_reset(void)
{
	memset(mock_regs, 0, sizeof(mock_regs));
	mock_count = 0;
}

static void mock_set(uint32_t sid, uint32_t addr, uint8_t val, int fail)
{
	for (unsigned i = 0; i < mock_count; i++) {
		if (mock_regs[i].sid == sid && mock_regs[i].addr == addr) {
			mock_regs[i].val = val;
			mock_regs[i].fail = fail;
			return;
		}
	}
	assert(mock_count < 64);
	mock_regs[mock_count].sid = sid;
	mock_regs[mock_count].addr = addr;
	mock_regs[mock_count].val = val;
	mock_regs[mock_count].fail = fail;
	mock_count++;
}

int spmi_init(void)
{
	return 0;
}

int spmi_read(uint32_t sid, uint32_t addr, uint8_t *out)
{
	for (unsigned i = 0; i < mock_count; i++) {
		if (mock_regs[i].sid == sid && mock_regs[i].addr == addr) {
			if (mock_regs[i].fail)
				return -1;
			*out = mock_regs[i].val;
			return 0;
		}
	}
	return -1;
}

int spmi_write(uint32_t sid, uint32_t addr, uint8_t val)
{
	mock_set(sid, addr, val, 0);
	return 0;
}

/* --- Tests --- */
static void test_cmdline(void)
{
	char buf[CMDLINE_TOTAL_SIZE];
	memset(buf, 0, sizeof(buf));

	/* Plant 16-byte ramlog canary in [592..607]. */
	static const uint8_t canary[16] = {
		0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
		0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x12, 0x34
	};
	memcpy(buf + CMDLINE_USABLE_SIZE, canary, 16);
	strcpy(buf, "debug=0xc serial=3 sweetgpu=1 sweetmtl=2 -noprogress");

	assert(cmdline_apply(buf, CMDLINE_USABLE_SIZE, "sweetgpu=0 sweetmtl=0", NULL) == 0);
	assert(strcmp(buf, "debug=0xc serial=3 -noprogress sweetgpu=0 sweetmtl=0") == 0);
	assert(memcmp(buf + CMDLINE_USABLE_SIZE, canary, 16) == 0);

	assert(cmdline_apply(buf, CMDLINE_USABLE_SIZE, "sweetfb_noconsole=0 -v", "-noprogress") == 0);
	assert(strcmp(buf, "debug=0xc serial=3 sweetgpu=0 sweetmtl=0 sweetfb_noconsole=0 -v") == 0);
	assert(memcmp(buf + CMDLINE_USABLE_SIZE, canary, 16) == 0);

	/* Stress test near 591-byte cap: tail must stay completely untouched. */
	memset(buf, 'a', 580);
	buf[580] = '\0';
	int rc = cmdline_apply(buf, CMDLINE_USABLE_SIZE, "sweetnofstab=1", NULL);
	assert(rc == -1);
	assert(strlen(buf) < CMDLINE_USABLE_SIZE);
	assert(memcmp(buf + CMDLINE_USABLE_SIZE, canary, 16) == 0);
}

static void test_pmic_keys(void)
{
	mock_reset();
	/* Idle: PON=0, GPIO2=1 (active low pulled up) */
	mock_set(0, 0x0810, 0x00, 0);
	mock_set(4, 0xc110, 0x01, 0);
	assert(pmic_read_keys() == 0);

	/* Power + Vol-Up */
	mock_set(0, 0x0810, 0x01, 0);
	mock_set(4, 0xc110, 0x00, 0);
	assert(pmic_read_keys() == (PMIC_KEY_POWER | PMIC_KEY_VOL_UP));

	/* Vol-Down only */
	mock_set(0, 0x0810, 0x02, 0);
	mock_set(4, 0xc110, 0x01, 0);
	assert(pmic_read_keys() == PMIC_KEY_VOL_DOWN);

	/* SPMI failure on GPIO2 must not falsely trigger Vol-Up */
	mock_set(0, 0x0810, 0x00, 0);
	mock_set(4, 0xc110, 0x00, 1);
	assert(pmic_read_keys() == 0);
}

static void setup_battery_regs(uint16_t raw_v, uint16_t raw_i, uint8_t subtype,
			       uint8_t usb, uint8_t path, uint8_t chg)
{
	mock_reset();
	mock_set(0, 0x4804, 0x0d, 0);
	mock_set(0, 0x4805, subtype, 0);
	mock_set(0, 0x4808, 0x01, 0);
	mock_set(0, 0x48c0, (uint8_t)(raw_v & 0xffu), 0);
	mock_set(0, 0x48c1, (uint8_t)(raw_v >> 8), 0);
	mock_set(0, 0x48c2, (uint8_t)(raw_i & 0xffu), 0);
	mock_set(0, 0x48c3, (uint8_t)(raw_i >> 8), 0);
	mock_set(0, 0x1310, usb, 0);
	mock_set(0, 0x110b, path, 0);
	mock_set(0, 0x1006, chg, 0);
	mock_set(0, 0x1007, 0x00, 0);
	mock_set(0, 0x100d, 0x00, 0);
}

static void test_pmic_battery(void)
{
	struct pmic_battery bat;

	/* ~4020 mV -> raw = 4020 * 1e6 / 194637 = 20654 */
	/* Charging 500 mA on subtype 3 -> negative raw: -(500e6 / 152588) = -3277 = 0xf333 */
	setup_battery_regs(20654u, 0xf333u, 3u, 0x10u, 0x11u, 0x02u);
	assert(pmic_read_battery(&bat) == 0);
	assert(bat.valid == 1);
	assert(bat.mv >= 4019u && bat.mv <= 4021u);
	assert(bat.current_valid == 1);
	assert(bat.ma >= 499 && bat.ma <= 501);
	assert(bat.external == 1 && bat.charging == 1 && bat.full == 0);
	assert(pmic_battery_safe(&bat) == 1);

	/* Exact 3600 mV boundary -> raw = ceil(3600e6 / 194637) = 18496 -> 3600 mV */
	setup_battery_regs(18496u, 0x0000u, 3u, 0x00u, 0x00u, 0x00u);
	assert(pmic_read_battery(&bat) == 0);
	assert(bat.mv == 3600u);
	assert(pmic_battery_safe(&bat) == 1);

	/* Low 3550 mV -> raw = 18239 -> unsafe */
	setup_battery_regs(18239u, 0x0000u, 3u, 0x00u, 0x00u, 0x00u);
	assert(pmic_read_battery(&bat) == 0);
	assert(bat.mv >= 3549u && bat.mv <= 3551u);
	assert(pmic_battery_safe(&bat) == 0);

	/* Missing QG type */
	mock_set(0, 0x4804, 0x00, 0);
	assert(pmic_read_battery(&bat) == -1);
	assert(bat.valid == 0);
	assert(pmic_battery_safe(&bat) == 0);

	/* PON spare reason preserves bit 0 */
	mock_reset();
	mock_set(0, 0x088f, 0x01, 0);
	assert(pmic_reboot_reason_set(PMIC_PON_REASON_BOOTLOADER) == 0);
	uint8_t rb = 0;
	assert(spmi_read(0, 0x088f, &rb) == 0);
	assert(rb == 0x05);
	assert(pmic_reboot_reason_set(PMIC_PON_REASON_NORMAL) == 0);
	assert(spmi_read(0, 0x088f, &rb) == 0);
	assert(rb == 0x01);
}

static void test_menu(void)
{
	for (int i = 0; i < MENU_ITEM_COUNT; i++) {
		assert(strlen(menu_item_label(i)) > 0);
		assert(strlen(menu_item_desc(i)) > 0);
	}
	assert(menu_nav_step(0, PMIC_KEY_VOL_UP) == MENU_ITEM_COUNT - 1);
	assert(menu_nav_step(MENU_ITEM_COUNT - 1, PMIC_KEY_VOL_DOWN) == 0);
	assert(menu_nav_step(3, PMIC_KEY_VOL_DOWN) == 4);

	const char *add = NULL, *del = NULL;
	menu_boot_args(MENU_BOOT_NORMAL, &add, &del);
	assert(add == NULL && del == NULL);

	menu_boot_args(MENU_BOOT_SAFE, &add, &del);
	assert(strcmp(add, "sweetnofstab=1") == 0);

	menu_boot_args(MENU_BOOT_VERBOSE, &add, &del);
	assert(strcmp(add, "sweetfb_noconsole=0 -v") == 0);

	menu_boot_args(MENU_BOOT_NOGPU, &add, &del);
	assert(strcmp(add, "sweetgpu=0 sweetmtl=0") == 0);
}

int main(void)
{
	test_cmdline();
	test_pmic_keys();
	test_pmic_battery();
	test_menu();
	printf("test_host: ALL PASSED\n");
	return 0;
}
