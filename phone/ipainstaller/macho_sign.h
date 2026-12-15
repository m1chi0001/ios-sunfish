#ifndef SUNFISH_MACHO_SIGN_H
#define SUNFISH_MACHO_SIGN_H

#include <stddef.h>

/*
 * Returns 1 if path begins with a 64-bit Mach-O or FAT header, 0 otherwise,
 * or -1 on I/O error.
 */
int macho_is_macho(const char *path);

/*
 * Checks LC_ENCRYPTION_INFO / LC_ENCRYPTION_INFO_64 (on the ARM64 slice if FAT).
 * Sets *is_encrypted to 1 if cryptid != 0, 0 otherwise. Non-Mach-O files set *is_encrypted = 0.
 * Returns 0 on success, -1 on error (writes description to errbuf if non-NULL).
 */
int macho_check_encrypted(const char *path, int *is_encrypted, char *errbuf, size_t errsz);

/*
 * Ad-hoc signs a Mach-O executable or dylib in-place (thinning FAT binaries to ARM64 first).
 * Preserves any existing embedded XML entitlements blob when present.
 * Returns 0 on success, -1 on error (writes description to errbuf if non-NULL).
 */
int macho_adhoc_sign(const char *path, const char *ident, char *errbuf, size_t errsz);

#endif
