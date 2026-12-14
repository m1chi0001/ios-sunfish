#pragma once
#include <stdint.h>
#include "pmic.h"

enum menu_action {
	MENU_BOOT_NORMAL = 0,
	MENU_BOOT_SAFE,
	MENU_BOOT_VERBOSE,
	MENU_BOOT_NOGPU,
	MENU_VIEW_LOGS,
	MENU_DIAG,
	MENU_REBOOT_NORMAL,
	MENU_REBOOT_FASTBOOT,
	MENU_ITEM_COUNT
};

struct menu_ctx {
	int spmi_ok;
	int ufs_ok;
	int has_payload;
	int standalone;
	uintptr_t dtb;
	uintptr_t fb_base;
	uint32_t fb_stride;
	struct pmic_battery bat;
};

/* Pure helpers (host-testable, zero pointer-table relocations). */
const char *menu_item_label(int idx);
const char *menu_item_desc(int idx);
void menu_boot_args(enum menu_action act, const char **add_args, const char **del_args);
int menu_nav_step(int cur, uint32_t pressed_edges);

#ifndef SHIM_HOST_TEST
/* Interactive OLED menu loop; returns selected boot or reboot action. */
enum menu_action menu_run(const struct menu_ctx *ctx);
void menu_show_logs(int ufs_ok);
void menu_show_diag(const struct menu_ctx *ctx);
#endif
