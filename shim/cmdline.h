#pragma once

/*
 * XNU boot_args.CommandLine is 608 bytes; tools/mkpayload.py places the
 * 16-byte ramlog symbol VAs in the last 16 bytes (592..607). Never touch them.
 */
#define CMDLINE_TOTAL_SIZE	608u
#define CMDLINE_RAMLOG_TAIL	16u
#define CMDLINE_USABLE_SIZE	(CMDLINE_TOTAL_SIZE - CMDLINE_RAMLOG_TAIL)

/*
 * Edit whitespace-separated boot-args in place within usable_size bytes
 * (including the terminating NUL). Tokens matching any key in del_args or
 * add_args are stripped first, then add_args are appended.
 * Returns 0 on success, -1 if truncated or invalid arguments.
 */
int cmdline_apply(char *buf, unsigned usable_size, const char *add_args, const char *del_args);
