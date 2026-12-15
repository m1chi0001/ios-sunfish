#include "macho_sign.h"

#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static void make_synthetic_encrypted_macho(const char *path)
{
	/* Minimal valid MH_MAGIC_64 + 1 LC_ENCRYPTION_INFO_64 (cryptid = 1) */
	uint32_t buf[64];
	memset(buf, 0, sizeof(buf));
	buf[0] = 0xfeedfacfu; /* MH_MAGIC_64 */
	buf[1] = 0x0100000cu; /* ARM64 */
	buf[2] = 0;
	buf[3] = 2; /* MH_EXECUTE */
	buf[4] = 1; /* ncmds */
	buf[5] = 24; /* sizeofcmds */
	/* LC_ENCRYPTION_INFO_64 at index 8 (offset 32) */
	buf[8] = 0x2cu;
	buf[9] = 24u;
	buf[10] = 4096;
	buf[11] = 4096;
	buf[12] = 1; /* cryptid = 1 */
	buf[13] = 0;

	FILE *f = fopen(path, "wb");
	assert(f != NULL);
	assert(fwrite(buf, 1, sizeof(buf), f) == sizeof(buf));
	fclose(f);
}

static void verify_ldid(const char *path, int expect_ents)
{
	char cmd[1024];
	snprintf(cmd, sizeof(cmd), "ldid -h \"%s\" >/dev/null", path);
	assert(system(cmd) == 0);
	if (expect_ents) {
		snprintf(cmd, sizeof(cmd), "ldid -e \"%s\" | grep -q 'platform-application'", path);
		assert(system(cmd) == 0);
	}
}

int main(int argc, char **argv)
{
	if (argc < 3) {
		fprintf(stderr, "usage: %s UNSIGNED_ARM64_BIN SIGNED_WITH_ENTS_ARM64_BIN\n", argv[0]);
		return 2;
	}
	const char *unsigned_src = argv[1];
	const char *signed_src = argv[2];
	char err[256] = {0};

	/* 1. Encrypted check on synthetic binary */
	const char *enc_path = "/tmp/test_enc_macho.bin";
	make_synthetic_encrypted_macho(enc_path);
	assert(macho_is_macho(enc_path) == 1);
	int is_enc = 0;
	assert(macho_check_encrypted(enc_path, &is_enc, err, sizeof(err)) == 0);
	assert(is_enc == 1);
	unlink(enc_path);

	/* 2. Non-Mach-O check */
	const char *txt_path = "/tmp/test_not_macho.txt";
	FILE *tf = fopen(txt_path, "wb");
	assert(tf != NULL);
	fprintf(tf, "hello world non macho\n");
	fclose(tf);
	assert(macho_is_macho(txt_path) == 0);
	is_enc = 1;
	assert(macho_check_encrypted(txt_path, &is_enc, err, sizeof(err)) == 0);
	assert(is_enc == 0);
	unlink(txt_path);

	/* 3. Sign unsigned real ARM64 binary */
	char copy1[] = "/tmp/test_sign_unsigned.bin";
	char cmd[1024];
	snprintf(cmd, sizeof(cmd), "cp \"%s\" \"%s\"", unsigned_src, copy1);
	assert(system(cmd) == 0);
	is_enc = 1;
	assert(macho_check_encrypted(copy1, &is_enc, err, sizeof(err)) == 0);
	assert(is_enc == 0);
	if (macho_adhoc_sign(copy1, "org.iosonpixel.test1", err, sizeof(err)) != 0) {
		fprintf(stderr, "sign copy1 failed: %s\n", err);
		return 1;
	}
	verify_ldid(copy1, 0);
	unlink(copy1);

	/* 4. Re-sign signed ARM64 binary with embedded entitlements and confirm preserved */
	char copy2[] = "/tmp/test_sign_ents.bin";
	snprintf(cmd, sizeof(cmd), "cp \"%s\" \"%s\"", signed_src, copy2);
	assert(system(cmd) == 0);
	if (macho_adhoc_sign(copy2, "org.iosonpixel.test2", err, sizeof(err)) != 0) {
		fprintf(stderr, "sign copy2 failed: %s\n", err);
		return 1;
	}
	verify_ldid(copy2, 1);
	unlink(copy2);

	printf("test_macho_sign: ALL PASSED\n");
	return 0;
}
