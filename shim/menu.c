/*
 * Interactive OLED bootloader menu for Google Pixel 4a (sunfish).
 *
 * Uses Vol+ / Vol- to navigate, Power to select, with a 3-second auto-boot
 * countdown when a SWEETXNU payload is loaded and a 3600 mV battery safety gate.
 *
 * NOTE: Never use static pointer arrays (const char *arr[]) here — shim/build.sh
 * enforces zero R_AARCH64_ABS64 relocations in C objects.
 */
#include "menu.h"

const char *menu_item_label(int idx)
{
	switch (idx) {
	case MENU_BOOT_NORMAL:
		return "Normal iOS 16 Boot";
	case MENU_BOOT_SAFE:
		return "Safe Mode (no fstab)";
	case MENU_BOOT_VERBOSE:
		return "Verbose Console";
	case MENU_BOOT_NOGPU:
		return "Software / No GPU";
	case MENU_VIEW_LOGS:
		return "View UFS Logs";
	case MENU_DIAG:
		return "Hardware Diagnostics";
	case MENU_REBOOT_NORMAL:
		return "Reboot Normal (Android)";
	case MENU_REBOOT_FASTBOOT:
		return "Reboot to Fastboot";
	default:
		return "Unknown";
	}
}

const char *menu_item_desc(int idx)
{
	switch (idx) {
	case MENU_BOOT_NORMAL:
		return "Boot XNU with payload defaults";
	case MENU_BOOT_SAFE:
		return "Add sweetnofstab=1 (skip /etc/fstab)";
	case MENU_BOOT_VERBOSE:
		return "Add sweetfb_noconsole=0 -v";
	case MENU_BOOT_NOGPU:
		return "Force sweetgpu=0 sweetmtl=0";
	case MENU_VIEW_LOGS:
		return "Browse SHIMLOG & XNULOG from UFS";
	case MENU_DIAG:
		return "Live battery, keys, CPU, PON & FB";
	case MENU_REBOOT_NORMAL:
		return "Clear PON reason and reboot";
	case MENU_REBOOT_FASTBOOT:
		return "Enter fastboot bootloader";
	default:
		return "";
	}
}

void menu_boot_args(enum menu_action act, const char **add_args, const char **del_args)
{
	const char *add = 0;
	const char *del = 0;
	switch (act) {
	case MENU_BOOT_SAFE:
		add = "sweetnofstab=1";
		break;
	case MENU_BOOT_VERBOSE:
		add = "sweetfb_noconsole=0 -v";
		break;
	case MENU_BOOT_NOGPU:
		add = "sweetgpu=0 sweetmtl=0";
		break;
	case MENU_BOOT_NORMAL:
	default:
		break;
	}
	if (add_args)
		*add_args = add;
	if (del_args)
		*del_args = del;
}

int menu_nav_step(int cur, uint32_t pressed_edges)
{
	if (cur < 0 || cur >= MENU_ITEM_COUNT)
		cur = 0;
	if (pressed_edges & PMIC_KEY_VOL_UP)
		cur = (cur + MENU_ITEM_COUNT - 1) % MENU_ITEM_COUNT;
	if (pressed_edges & PMIC_KEY_VOL_DOWN)
		cur = (cur + 1) % MENU_ITEM_COUNT;
	return cur;
}

#ifndef SHIM_HOST_TEST

#include "console.h"
#include "fdt.h"
#include "log.h"
#include "sde.h"
#include "spmi.h"
#include "ufs.h"
#include "util.h"

#define MENU_AUTOBOOT_SECS	3u
#define LOWBAT_OVERRIDE_MS	2000u
#define POLL_INTERVAL_MS	25u
#define LOG_BLOCK_SZ		4096u
#define XNU_RING_SIZE		(4u << 20)
#define XNU_TAIL_BYTES		(32u * 1024u)
#define MAX_LOG_PAGES		256u

struct sweetlog_hdr {
	char magic[8];
	uint32_t version, size;
	uint64_t total, seq;
};

static char log_page_buf[UFS_SCRATCH_BLOCKS * LOG_BLOCK_SZ] __attribute__((aligned(4096)));

static uint64_t cnt_freq(void)
{
	uint64_t f = rsr("cntfrq_el0");
	return f ? f : 19200000ULL;
}

static uint32_t wait_key_press(uint32_t *last_state)
{
	for (;;) {
		uint32_t now = pmic_read_keys();
		uint32_t edges = now & ~(*last_state);
		*last_state = now;
		if (edges)
			return edges;
		delay_ms(POLL_INTERVAL_MS);
	}
}

static void drain_keys(uint32_t *last_state)
{
	for (unsigned i = 0; i < 40; i++) {
		uint32_t now = pmic_read_keys();
		*last_state = now;
		if (now == 0)
			return;
		delay_ms(POLL_INTERVAL_MS);
	}
}

static void draw_header(const struct menu_ctx *ctx, const struct pmic_battery *bat)
{
	char line[64];
	fmt_snprintf(line, sizeof(line), " SUNFISH iOS 16 BOOTLOADER [%s]",
		     ctx->standalone ? "BOOT_B" : "RAM");
	con_row_bar(0, line, YELLOW, HEADER_BG);

	if (bat->valid) {
		const char *chg = bat->full ? "FULL" : (bat->charging ? "CHG" : (bat->external ? "USB" : "BAT"));
		fmt_snprintf(line, sizeof(line), " %umV %d%% %dmA [%s] | UFS:%s PAY:%s",
			     (unsigned)bat->mv, (int)bat->est_pct, (int)bat->ma, chg,
			     ctx->ufs_ok ? "OK" : "ERR",
			     ctx->has_payload ? "OK" : "NO");
	} else {
		fmt_snprintf(line, sizeof(line), " BAT:N/A (SPMI:%s) | UFS:%s PAY:%s",
			     ctx->spmi_ok ? "OK" : "ERR",
			     ctx->ufs_ok ? "OK" : "ERR",
			     ctx->has_payload ? "OK" : "NO");
	}
	uint32_t bat_fg = (bat->valid && !pmic_battery_safe(bat)) ? RED : CYAN;
	con_row_bar(1, line, bat_fg, DARK_BG);
	con_row_bar(2, "-----------------------------------------", GRAY, DARK_BG);
}

static void draw_menu_items(int sel)
{
	char line[64];
	for (int i = 0; i < MENU_ITEM_COUNT; i++) {
		const char *pfx = (i == sel) ? " > " : "   ";
		fmt_snprintf(line, sizeof(line), "%s%s", pfx, menu_item_label(i));
		uint32_t fg = WHITE;
		uint32_t bg = (i == sel) ? SEL_BG : DARK_BG;
		if (i == MENU_REBOOT_FASTBOOT && i != sel)
			fg = AMBER;
		con_row_bar(4 + i * 2, line, fg, bg);
	}
	fmt_snprintf(line, sizeof(line), " %s", menu_item_desc(sel));
	con_row_bar(22, line, CYAN, DARK_BG);
}

static void draw_footer(int has_payload, int countdown_active, unsigned secs_left)
{
	char line[64];
	con_row_bar(24, " Vol+:Up  Vol-:Down  Power:Select", GRAY, DARK_BG);
	if (countdown_active && has_payload) {
		fmt_snprintf(line, sizeof(line), " Auto-boot Normal in %u s (any key cancels)",
			     secs_left);
		con_row_bar(25, line, GREEN, DARK_GREEN);
	} else if (has_payload) {
		con_row_bar(25, " Auto-boot cancelled - waiting for user", YELLOW, DARK_BG);
	} else {
		con_row_bar(25, " No SWEETXNU payload: diagnostics/reboot", AMBER, DARK_BG);
	}
}

static int low_battery_gate(const struct menu_ctx *ctx)
{
	struct pmic_battery bat = ctx->bat;
	uint64_t freq = cnt_freq();
	uint64_t hold_start = 0;
	uint32_t last_pct = 999u;
	char line[64];

	con_clear(DARK_RED);
	con_row_bar(0, " ! BATTERY TOO LOW FOR BOOT (<3600 mV) !", YELLOW, RED);
	fmt_snprintf(line, sizeof(line), " Measured: %u mV (%u%%)  %s",
		     (unsigned)bat.mv, (unsigned)bat.est_pct,
		     bat.charging ? "CHARGING" : "NOT CHARGING");
	con_row_bar(2, line, WHITE, DARK_RED);
	con_row_bar(4, " Booting XNU below 3600 mV risks brownout", WHITE, DARK_RED);
	con_row_bar(5, " or UFS corruption. Charge the phone!", WHITE, DARK_RED);
	con_row_bar(8, " [Vol-]           Reboot to Fastboot", GREEN, DARK_RED);
	con_row_bar(10, " [Hold Vol+ + Pwr 2s] Force Continue", AMBER, DARK_RED);

	uint32_t prev = pmic_read_keys();
	drain_keys(&prev);

	for (;;) {
		uint32_t keys = pmic_read_keys();
		if ((keys & ~prev) & PMIC_KEY_VOL_DOWN)
			return 0;	/* reboot to fastboot */
		prev = keys;

		if ((keys & (PMIC_KEY_VOL_UP | PMIC_KEY_POWER)) ==
		    (PMIC_KEY_VOL_UP | PMIC_KEY_POWER)) {
			uint64_t now = ticks_now();
			if (!hold_start)
				hold_start = now;
			uint64_t ms = ((now - hold_start) * 1000ULL) / freq;
			uint32_t pct = (uint32_t)(ms * 100ULL / LOWBAT_OVERRIDE_MS);
			if (pct > 100u)
				pct = 100u;
			if (pct != last_pct) {
				fmt_snprintf(line, sizeof(line), " Override hold: %u%% (%lu/%u ms)",
					     (unsigned)pct, (unsigned long)ms, LOWBAT_OVERRIDE_MS);
				con_row_bar(12, line, YELLOW, DARK_RED);
				last_pct = pct;
			}
			if (ms >= LOWBAT_OVERRIDE_MS)
				return 1;
		} else {
			if (hold_start) {
				hold_start = 0;
				last_pct = 999u;
				con_row_bar(12, " Override released.", GRAY, DARK_RED);
			}
		}
		delay_ms(POLL_INTERVAL_MS);
	}
}

static void browse_text_buffer(const char *what, const char *s, unsigned len, uint32_t bg)
{
	unsigned starts[MAX_LOG_PAGES];
	unsigned pages = 0, pos = 0;

	while (pos < len && pages < MAX_LOG_PAGES) {
		starts[pages++] = pos;
		con_home();
		con_skip();	/* title */
		con_skip();	/* controls */
		pos += con_text(s + pos, len - pos, 0);
	}
	if (pages == 0) {
		starts[0] = 0;
		pages = 1;
	}

	unsigned page = pages - 1u;	/* start at newest tail */
	uint32_t prev = pmic_read_keys();
	drain_keys(&prev);

	for (;;) {
		char hdr[64];
		fmt_snprintf(hdr, sizeof(hdr), " %s %u/%u (@%u, %uB)",
			     what, page + 1u, pages, starts[page], len);
		con_clear(bg);
		con_row_bar(0, hdr, YELLOW, HEADER_BG);
		con_row_bar(1, " Vol+:Prev  Vol-:Next  Power:NextLog/Exit", CYAN, bg);
		con_set_row(2);
		unsigned end = (page + 1u < pages) ? starts[page + 1u] : len;
		if (end > starts[page])
			con_text(s + starts[page], end - starts[page], WHITE);
		else
			con_text("(empty)\n", 8, GRAY);

		uint32_t edges = wait_key_press(&prev);
		if (edges & PMIC_KEY_POWER)
			return;
		if (edges & PMIC_KEY_VOL_UP)
			page = (page == 0) ? pages - 1u : page - 1u;
		if (edges & PMIC_KEY_VOL_DOWN)
			page = (page + 1u >= pages) ? 0 : page + 1u;
	}
}

void menu_show_logs(int ufs_ok)
{
	if (!ufs_ok) {
		static const char msg[] = "ufs_init() failed; cannot read SHIMLOG/XNULOG.\nPress Power to return.";
		con_clear(DARK_RED);
		con_row_bar(0, " UFS LOG VIEWER - UFS UNAVAILABLE", YELLOW, RED);
		con_set_row(2);
		con_text(msg, (unsigned)(sizeof(msg) - 1u), WHITE);
		uint32_t prev = pmic_read_keys();
		drain_keys(&prev);
		while (!(wait_key_press(&prev) & PMIC_KEY_POWER))
			;
		return;
	}

	/* 1. SHIMLOG */
	int err = 0;
	for (uint32_t i = 0; i < UFS_SCRATCH_BLOCKS; i += 16) {
		if (ufs_scratch_read(i, 16, log_page_buf + i * LOG_BLOCK_SZ)) {
			err = 1;
			break;
		}
	}
	if (err) {
		static const char rerr[] = "ufs_scratch_read failed\n";
		browse_text_buffer("SHIMLOG", rerr, (unsigned)(sizeof(rerr) - 1u), DARK_RED);
	} else {
		unsigned slen = 0;
		while (slen < sizeof(log_page_buf) && log_page_buf[slen])
			slen++;
		browse_text_buffer("SHIMLOG", log_page_buf, slen, DARK_BG);
	}

	/* 2. XNULOG */
	static char blk[LOG_BLOCK_SZ] __attribute__((aligned(4096)));
	if (ufs_scratch_read(UFS_SCRATCH_BLOCKS, 1, blk)) {
		static const char xerr[] = "ufs_scratch_read header failed\n";
		browse_text_buffer("XNULOG", xerr, (unsigned)(sizeof(xerr) - 1u), DARK_RED);
		return;
	}
	struct sweetlog_hdr h;
	vcopy(&h, blk, sizeof(h));
	static const char want[8] = { 'S', 'W', 'E', 'E', 'T', 'L', 'O', 'G' };
	int magic_ok = 1;
	for (int i = 0; i < 8; i++) {
		if (h.magic[i] != want[i])
			magic_ok = 0;
	}
	if (!magic_ok || h.size != XNU_RING_SIZE || h.total == 0) {
		unsigned n = (unsigned)fmt_snprintf(log_page_buf, sizeof(log_page_buf),
						    "No valid SWEETLOG header (%02x %02x %02x %02x)\n",
						    (unsigned)(uint8_t)blk[0],
						    (unsigned)(uint8_t)blk[1],
						    (unsigned)(uint8_t)blk[2],
						    (unsigned)(uint8_t)blk[3]);
		browse_text_buffer("XNULOG", log_page_buf, n, DARK_BG);
		return;
	}

	unsigned n = (unsigned)fmt_snprintf(log_page_buf, sizeof(log_page_buf),
					    "sweetlog v%u size 0x%x total %lu seq %lu\n",
					    (unsigned)h.version, (unsigned)h.size,
					    (unsigned long)h.total, (unsigned long)h.seq);
	uint64_t want_bytes = h.total < XNU_TAIL_BYTES ? h.total : XNU_TAIL_BYTES;
	uint64_t from = h.total - want_bytes;
	unsigned xlen = n;
	for (uint64_t pos = from; pos < h.total && xlen + 1u < sizeof(log_page_buf);) {
		uint32_t off = (uint32_t)(pos % XNU_RING_SIZE);
		uint32_t b = off / LOG_BLOCK_SZ;
		if (ufs_scratch_read(UFS_SCRATCH_BLOCKS + 1u + b, 1, blk)) {
			xlen += (unsigned)fmt_snprintf(log_page_buf + xlen,
						       (unsigned)(sizeof(log_page_buf) - xlen),
						       "\n[read err at block %u]\n", (unsigned)b);
			break;
		}
		uint32_t take = LOG_BLOCK_SZ - (off % LOG_BLOCK_SZ);
		if (take > h.total - pos)
			take = (uint32_t)(h.total - pos);
		if (take > (unsigned)(sizeof(log_page_buf) - xlen - 1u))
			take = (unsigned)(sizeof(log_page_buf) - xlen - 1u);
		vcopy(log_page_buf + xlen, blk + (off % LOG_BLOCK_SZ), take);
		xlen += take;
		pos += take;
	}
	browse_text_buffer("XNULOG", log_page_buf, xlen, 0xff000810u);
}

void menu_show_diag(const struct menu_ctx *ctx)
{
	static const uint16_t pon_regs[] = {
		0x808, 0x809, 0x80a, 0x80c, 0x810, 0x85a, 0x85b, 0x88c, 0x88f
	};
	char line[64];
	uint32_t prev = pmic_read_keys();
	drain_keys(&prev);

	con_clear(DARK_BG);
	con_row_bar(0, " LIVE HARDWARE DIAGNOSTICS (Power: Back)", YELLOW, HEADER_BG);

	uint64_t rd_lo = 0, rd_hi = 0;
	fdt_chosen_u64(ctx->dtb, "linux,initrd-start", &rd_lo);
	fdt_chosen_u64(ctx->dtb, "linux,initrd-end", &rd_hi);

	fmt_snprintf(line, sizeof(line), " EL:%lu MIDR:%lx",
		     (unsigned long)(rsr("currentel") >> 2),
		     (unsigned long)rsr("midr_el1"));
	con_row_bar(2, line, WHITE, DARK_BG);

	fmt_snprintf(line, sizeof(line), " MPIDR:%lx FRQ:%lu",
		     (unsigned long)rsr("mpidr_el1"),
		     (unsigned long)rsr("cntfrq_el0"));
	con_row_bar(3, line, WHITE, DARK_BG);

	fmt_snprintf(line, sizeof(line), " FB:%lx STRIDE:%u",
		     (unsigned long)ctx->fb_base, (unsigned)ctx->fb_stride);
	con_row_bar(4, line, WHITE, DARK_BG);

	fmt_snprintf(line, sizeof(line), " DTB:%lx RD:%lx-%lx",
		     (unsigned long)ctx->dtb, (unsigned long)rd_lo, (unsigned long)rd_hi);
	con_row_bar(5, line, WHITE, DARK_BG);

	fmt_snprintf(line, sizeof(line), " SPMI:%s  UFS:%s  PAYLOAD:%s  MODE:%s",
		     ctx->spmi_ok ? "OK" : "ERR",
		     ctx->ufs_ok ? "OK" : "ERR",
		     ctx->has_payload ? "YES" : "NO",
		     ctx->standalone ? "BOOT_B" : "RAM");
	con_row_bar(6, line, CYAN, DARK_BG);

	if (ctx->spmi_ok) {
		unsigned pos = (unsigned)fmt_snprintf(line, sizeof(line), " PON:");
		for (unsigned i = 0; i < (unsigned)(sizeof(pon_regs) / sizeof(pon_regs[0])); i++) {
			uint8_t v = 0;
			int rc = spmi_read(0, pon_regs[i], &v);
			pos += (unsigned)fmt_snprintf(line + pos,
						      (unsigned)(sizeof(line) - pos),
						      rc ? " --" : " %02x", (unsigned)v);
		}
		con_row_bar(7, line, GRAY, DARK_BG);
	}

	for (;;) {
		struct pmic_battery bat;
		if (ctx->spmi_ok && pmic_read_battery(&bat) == 0 && bat.valid) {
			fmt_snprintf(line, sizeof(line), " BAT: %umV (%u%%) I=%dmA USB=%d CHG=%d",
				     (unsigned)bat.mv, (unsigned)bat.est_pct,
				     (int)bat.ma, bat.external, bat.charging);
			con_row_bar(9, line, pmic_battery_safe(&bat) ? GREEN : RED, DARK_BG);
		} else {
			con_row_bar(9, " BAT: read failed or SPMI unavailable", RED, DARK_BG);
		}

		uint32_t k = pmic_read_keys();
		fmt_snprintf(line, sizeof(line), " KEYS: PWR=%d  VOL+=%d  VOL-=%d  (raw=0x%x)",
			     (k & PMIC_KEY_POWER) ? 1 : 0,
			     (k & PMIC_KEY_VOL_UP) ? 1 : 0,
			     (k & PMIC_KEY_VOL_DOWN) ? 1 : 0,
			     (unsigned)k);
		con_row_bar(11, line, YELLOW, DARK_BG);

		fmt_snprintf(line, sizeof(line), " UPTIME: %lu ms",
			     (unsigned long)(ticks_now() / (cnt_freq() / 1000ULL)));
		con_row_bar(13, line, GRAY, DARK_BG);

		uint32_t edges = k & ~prev;
		prev = k;
		if (edges & PMIC_KEY_POWER)
			return;
		delay_ms(100);
	}
}

enum menu_action menu_run(const struct menu_ctx *ctx)
{
	struct pmic_battery bat = ctx->bat;
	if (ctx->spmi_ok && bat.valid && !pmic_battery_safe(&bat)) {
		if (!low_battery_gate(ctx))
			return MENU_REBOOT_FASTBOOT;
	}

	int sel = ctx->has_payload ? MENU_BOOT_NORMAL : MENU_DIAG;
	int countdown_active = ctx->has_payload ? 1 : 0;
	unsigned last_secs = MENU_AUTOBOOT_SECS + 1u;
	uint64_t freq = cnt_freq();
	uint64_t t_start = ticks_now();
	uint64_t t_last_bat = t_start;
	uint32_t prev_keys = pmic_read_keys();
	drain_keys(&prev_keys);

	con_clear(DARK_BG);
	draw_header(ctx, &bat);
	draw_menu_items(sel);
	draw_footer(ctx->has_payload, countdown_active, MENU_AUTOBOOT_SECS);

	for (;;) {
		uint64_t now = ticks_now();
		uint32_t keys = pmic_read_keys();
		uint32_t edges = keys & ~prev_keys;
		prev_keys = keys;

		if (edges) {
			if (countdown_active) {
				countdown_active = 0;
				draw_footer(ctx->has_payload, 0, 0);
			}
			if (edges & (PMIC_KEY_VOL_UP | PMIC_KEY_VOL_DOWN)) {
				sel = menu_nav_step(sel, edges);
				draw_menu_items(sel);
			}
			if (edges & PMIC_KEY_POWER) {
				if (sel == MENU_VIEW_LOGS) {
					menu_show_logs(ctx->ufs_ok);
				} else if (sel == MENU_DIAG) {
					menu_show_diag(ctx);
				} else {
					return (enum menu_action)sel;
				}
				/* Redraw menu cleanly after returning from subscreen. */
				if (ctx->spmi_ok)
					pmic_read_battery(&bat);
				con_clear(DARK_BG);
				draw_header(ctx, &bat);
				draw_menu_items(sel);
				draw_footer(ctx->has_payload, 0, 0);
				drain_keys(&prev_keys);
				continue;
			}
		}

		if (countdown_active) {
			uint64_t elapsed_ms = ((now - t_start) * 1000ULL) / freq;
			if (elapsed_ms >= (uint64_t)MENU_AUTOBOOT_SECS * 1000ULL)
				return MENU_BOOT_NORMAL;
			unsigned left = MENU_AUTOBOOT_SECS - (unsigned)(elapsed_ms / 1000ULL);
			if (left != last_secs) {
				last_secs = left;
				draw_footer(ctx->has_payload, 1, left);
			}
		}

		/* Refresh battery header roughly every 2 seconds. */
		if (ctx->spmi_ok && ((now - t_last_bat) >= freq * 2ULL)) {
			t_last_bat = now;
			pmic_read_battery(&bat);
			draw_header(ctx, &bat);
		}

		delay_ms(POLL_INTERVAL_MS);
	}
}

#endif /* !SHIM_HOST_TEST */
