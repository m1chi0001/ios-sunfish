/*
 * ipa-helper: setuid root helper for IPAInstaller.app on Pixel 4a (sunfish iOS 16).
 * Extracts .ipa (ZIP via zlib), verifies Mach-O binaries are unencrypted,
 * thins & ad-hoc signs all Mach-O binaries inside the .app bundle, copies into
 * /Applications/<App>.app (marked with .sunfish-user-app), and runs lsreg -r.
 */
#include "macho_sign.h"

#include <CoreFoundation/CoreFoundation.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <zlib.h>

#define APPS_DIR        "/Applications"
#define MARKER_FILE     ".sunfish-user-app"
#define LSREG_BIN       "/var/local/bin/lsreg"
#define ROOT_UID        0
#define ADMIN_GID       80

static uint16_t rd16(const uint8_t *p)
{
	return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t rd32(const uint8_t *p)
{
	return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static int mkdir_p(const char *path, mode_t mode)
{
	char tmp[PATH_MAX];
	size_t len = strlen(path);
	if (len == 0 || len >= sizeof(tmp))
		return -1;
	memcpy(tmp, path, len + 1);
	for (char *p = tmp + 1; *p; p++) {
		if (*p == '/') {
			*p = '\0';
			if (mkdir(tmp, mode) < 0 && errno != EEXIST)
				return -1;
			*p = '/';
		}
	}
	if (mkdir(tmp, mode) < 0 && errno != EEXIST)
		return -1;
	return 0;
}

static int rm_rf(const char *path)
{
	struct stat st;
	if (lstat(path, &st) < 0)
		return errno == ENOENT ? 0 : -1;
	if (!S_ISDIR(st.st_mode))
		return unlink(path);
	DIR *d = opendir(path);
	if (!d)
		return -1;
	struct dirent *de;
	while ((de = readdir(d)) != NULL) {
		if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0)
			continue;
		char sub[PATH_MAX];
		snprintf(sub, sizeof(sub), "%s/%s", path, de->d_name);
		if (rm_rf(sub) < 0) {
			closedir(d);
			return -1;
		}
	}
	closedir(d);
	return rmdir(path);
}

static int is_safe_relpath(const char *p)
{
	if (!p || !p[0] || p[0] == '/' || strchr(p, '\\'))
		return 0;
	const char *s = p;
	while (*s) {
		const char *slash = strchr(s, '/');
		size_t len = slash ? (size_t)(slash - s) : strlen(s);
		if (len == 2 && s[0] == '.' && s[1] == '.')
			return 0;
		if (!slash)
			break;
		s = slash + 1;
	}
	return 1;
}

static int pread_exact(int fd, void *buf, size_t len, off_t off)
{
	size_t done = 0;
	while (done < len) {
		ssize_t r = pread(fd, (char *)buf + done, len - done, off + (off_t)done);
		if (r < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		if (r == 0)
			return -1;
		done += (size_t)r;
	}
	return 0;
}

static int write_exact(int fd, const void *buf, size_t len)
{
	size_t done = 0;
	while (done < len) {
		ssize_t w = write(fd, (const char *)buf + done, len - done);
		if (w < 0) {
			if (errno == EINTR)
				continue;
			return -1;
		}
		done += (size_t)w;
	}
	return 0;
}

/* Extract Payload/... entries from .ipa ZIP archive into workdir */
static int extract_ipa(const char *ipa_path, const char *workdir, char *app_name_out, size_t app_name_sz)
{
	int fd = open(ipa_path, O_RDONLY);
	if (fd < 0) {
		fprintf(stderr, "Nie mozna otworzyc %s: %s\n", ipa_path, strerror(errno));
		return -1;
	}
	struct stat st;
	if (fstat(fd, &st) < 0 || st.st_size < 22) {
		fprintf(stderr, "Plik .ipa jest uszkodzony lub zbyt maly.\n");
		close(fd);
		return -1;
	}
	off_t fsize = st.st_size;
	size_t tail_len = (size_t)(fsize > 65557 ? 65557 : fsize);
	uint8_t *tail = malloc(tail_len);
	if (!tail || pread_exact(fd, tail, tail_len, fsize - (off_t)tail_len) < 0) {
		free(tail);
		close(fd);
		fprintf(stderr, "Blad odczytu naglowka ZIP (.ipa).\n");
		return -1;
	}

	off_t eocd_pos = -1;
	for (ssize_t i = (ssize_t)tail_len - 22; i >= 0; i--) {
		if (tail[i] == 0x50 && tail[i + 1] == 0x4b && tail[i + 2] == 0x05 && tail[i + 3] == 0x06) {
			uint16_t clen = rd16(tail + i + 20);
			if ((size_t)i + 22 + clen == tail_len) {
				eocd_pos = i;
				break;
			}
		}
	}
	if (eocd_pos < 0) {
		free(tail);
		close(fd);
		fprintf(stderr, "Nie znaleziono katalogu ZIP (to nie jest poprawne archiwum .ipa).\n");
		return -1;
	}

	uint16_t nentries = rd16(tail + eocd_pos + 10);
	uint32_t cd_size = rd32(tail + eocd_pos + 12);
	uint32_t cd_off = rd32(tail + eocd_pos + 16);
	free(tail);

	if (cd_off == 0xffffffffu || cd_size == 0xffffffffu || (off_t)cd_off + (off_t)cd_size > fsize) {
		close(fd);
		fprintf(stderr, "Nieobslugiwany lub uszkodzony rozmiar archiwum ZIP.\n");
		return -1;
	}

	uint8_t *cd = malloc(cd_size ? cd_size : 1);
	if (!cd || (cd_size > 0 && pread_exact(fd, cd, cd_size, (off_t)cd_off) < 0)) {
		free(cd);
		close(fd);
		fprintf(stderr, "Blad odczytu katalogu centralnego ZIP.\n");
		return -1;
	}

	app_name_out[0] = '\0';
	uint32_t pos = 0;
	int extracted = 0;

	for (uint16_t e = 0; e < nentries && pos + 46 <= cd_size; e++) {
		if (rd32(cd + pos) != 0x02014b50u) {
			fprintf(stderr, "Uszkodzony wpis centralnego katalogu ZIP.\n");
			free(cd);
			close(fd);
			return -1;
		}
		uint16_t method = rd16(cd + pos + 10);
		uint32_t comp_sz = rd32(cd + pos + 20);
		uint32_t uncomp_sz = rd32(cd + pos + 24);
		uint16_t fn_len = rd16(cd + pos + 28);
		uint16_t ex_len = rd16(cd + pos + 30);
		uint16_t cm_len = rd16(cd + pos + 32);
		uint32_t ext_attr = rd32(cd + pos + 38);
		uint32_t lfh_off = rd32(cd + pos + 42);

		if (pos + 46 + fn_len + ex_len + cm_len > cd_size) {
			fprintf(stderr, "Przekroczenie bufora wpisu ZIP.\n");
			free(cd);
			close(fd);
			return -1;
		}
		char rel[PATH_MAX];
		size_t copy_fn = fn_len < sizeof(rel) - 1 ? fn_len : sizeof(rel) - 1;
		memcpy(rel, cd + pos + 46, copy_fn);
		rel[copy_fn] = '\0';
		pos += 46 + fn_len + ex_len + cm_len;

		if (!is_safe_relpath(rel)) {
			fprintf(stderr, "Odrzucono niebezpieczna sciezke w .ipa: %s\n", rel);
			free(cd);
			close(fd);
			return -1;
		}
		if (strncmp(rel, "Payload/", 8) != 0)
			continue;

		const char *after_payload = rel + 8;
		const char *slash = strchr(after_payload, '/');
		size_t top_len = slash ? (size_t)(slash - after_payload) : strlen(after_payload);
		if (top_len > 4 && top_len < app_name_sz &&
		    strncmp(after_payload + top_len - 4, ".app", 4) == 0) {
			if (!app_name_out[0]) {
				memcpy(app_name_out, after_payload, top_len);
				app_name_out[top_len] = '\0';
			}
		}

		char out_path[PATH_MAX];
		if (snprintf(out_path, sizeof(out_path), "%s/%s", workdir, rel) >= (int)sizeof(out_path)) {
			free(cd);
			close(fd);
			fprintf(stderr, "Zbyt dluga sciezka docelowa.\n");
			return -1;
		}

		if (rel[strlen(rel) - 1] == '/') {
			if (mkdir_p(out_path, 0755) < 0) {
				free(cd);
				close(fd);
				return -1;
			}
			continue;
		}

		/* Ensure parent dir exists */
		char parent[PATH_MAX];
		snprintf(parent, sizeof(parent), "%s", out_path);
		char *ls = strrchr(parent, '/');
		if (ls) {
			*ls = '\0';
			if (mkdir_p(parent, 0755) < 0) {
				free(cd);
				close(fd);
				return -1;
			}
		}

		uint8_t lfh[30];
		if ((off_t)lfh_off + 30 > fsize || pread_exact(fd, lfh, 30, (off_t)lfh_off) < 0 ||
		    rd32(lfh) != 0x04034b50u) {
			free(cd);
			close(fd);
			fprintf(stderr, "Uszkodzony naglowek lokalny ZIP dla %s\n", rel);
			return -1;
		}
		off_t data_off = (off_t)lfh_off + 30 + rd16(lfh + 26) + rd16(lfh + 28);
		if (data_off + (off_t)comp_sz > fsize) {
			free(cd);
			close(fd);
			fprintf(stderr, "Obciete dane ZIP dla %s\n", rel);
			return -1;
		}

		mode_t unix_mode = (mode_t)((ext_attr >> 16) & 0xffffu);
		int is_link = S_ISLNK(unix_mode);
		mode_t perm = (unix_mode & 0777u) ? (unix_mode & 0777u) : 0644u;

		if (method != 0 && method != 8) {
			fprintf(stderr, "Nieobslugiwana metoda kompresji (%u) dla %s\n", method, rel);
			free(cd);
			close(fd);
			return -1;
		}

		if (is_link && uncomp_sz < PATH_MAX) {
			char target[PATH_MAX];
			if (method == 0) {
				if (uncomp_sz > 0 && pread_exact(fd, target, uncomp_sz, data_off) < 0) {
					free(cd);
					close(fd);
					return -1;
				}
				target[uncomp_sz] = '\0';
			} else {
				uint8_t *cbuf = malloc(comp_sz ? comp_sz : 1);
				if (!cbuf || (comp_sz > 0 && pread_exact(fd, cbuf, comp_sz, data_off) < 0)) {
					free(cbuf);
					free(cd);
					close(fd);
					return -1;
				}
				z_stream zs = {0};
				zs.next_in = cbuf;
				zs.avail_in = comp_sz;
				zs.next_out = (Bytef *)target;
				zs.avail_out = sizeof(target) - 1;
				if (inflateInit2(&zs, -MAX_WBITS) != Z_OK || inflate(&zs, Z_FINISH) != Z_STREAM_END) {
					inflateEnd(&zs);
					free(cbuf);
					free(cd);
					close(fd);
					return -1;
				}
				target[zs.total_out] = '\0';
				inflateEnd(&zs);
				free(cbuf);
			}
			unlink(out_path);
			if (symlink(target, out_path) < 0) {
				free(cd);
				close(fd);
				return -1;
			}
			extracted++;
			continue;
		}

		unlink(out_path);
		int ofd = open(out_path, O_WRONLY | O_CREAT | O_TRUNC, perm);
		if (ofd < 0) {
			fprintf(stderr, "Blad tworzenia %s: %s\n", out_path, strerror(errno));
			free(cd);
			close(fd);
			return -1;
		}

		if (method == 0) {
			uint8_t buf[65536];
			uint32_t left = comp_sz;
			off_t roff = data_off;
			while (left > 0) {
				size_t ch = left > sizeof(buf) ? sizeof(buf) : left;
				if (pread_exact(fd, buf, ch, roff) < 0 || write_exact(ofd, buf, ch) < 0) {
					close(ofd);
					free(cd);
					close(fd);
					return -1;
				}
				roff += (off_t)ch;
				left -= (uint32_t)ch;
			}
		} else {
			uint8_t inbuf[65536], outbuf[65536];
			z_stream zs = {0};
			if (inflateInit2(&zs, -MAX_WBITS) != Z_OK) {
				close(ofd);
				free(cd);
				close(fd);
				return -1;
			}
			uint32_t left = comp_sz;
			off_t roff = data_off;
			int zret = Z_OK;
			while (left > 0 || zret != Z_STREAM_END) {
				if (zs.avail_in == 0 && left > 0) {
					size_t ch = left > sizeof(inbuf) ? sizeof(inbuf) : left;
					if (pread_exact(fd, inbuf, ch, roff) < 0) {
						inflateEnd(&zs);
						close(ofd);
						free(cd);
						close(fd);
						return -1;
					}
					roff += (off_t)ch;
					left -= (uint32_t)ch;
					zs.next_in = inbuf;
					zs.avail_in = (uInt)ch;
				}
				zs.next_out = outbuf;
				zs.avail_out = sizeof(outbuf);
				zret = inflate(&zs, left == 0 ? Z_FINISH : Z_NO_FLUSH);
				size_t have = sizeof(outbuf) - zs.avail_out;
				if (have > 0 && write_exact(ofd, outbuf, have) < 0) {
					inflateEnd(&zs);
					close(ofd);
					free(cd);
					close(fd);
					return -1;
				}
				if (zret == Z_STREAM_END)
					break;
				if (zret != Z_OK && zret != Z_BUF_ERROR) {
					inflateEnd(&zs);
					close(ofd);
					free(cd);
					close(fd);
					fprintf(stderr, "Blad dekompresji %s (%d)\n", rel, zret);
					return -1;
				}
			}
			inflateEnd(&zs);
		}
		fchmod(ofd, perm);
		close(ofd);
		extracted++;
	}

	free(cd);
	close(fd);
	if (!app_name_out[0] || extracted == 0) {
		fprintf(stderr, "Brak katalogu Payload/*.app w pliku .ipa.\n");
		return -1;
	}
	return 0;
}

static CFDictionaryRef read_plist_dict(const char *path)
{
	int fd = open(path, O_RDONLY);
	if (fd < 0)
		return NULL;
	struct stat st;
	if (fstat(fd, &st) < 0 || st.st_size <= 0 || st.st_size > 4 * 1024 * 1024) {
		close(fd);
		return NULL;
	}
	uint8_t *buf = malloc((size_t)st.st_size);
	if (!buf || pread_exact(fd, buf, (size_t)st.st_size, 0) < 0) {
		free(buf);
		close(fd);
		return NULL;
	}
	close(fd);
	CFDataRef data = CFDataCreateWithBytesNoCopy(kCFAllocatorDefault, buf, st.st_size, kCFAllocatorNull);
	CFPropertyListRef pl = CFPropertyListCreateWithData(kCFAllocatorDefault, data, kCFPropertyListImmutable, NULL, NULL);
	CFRelease(data);
	free(buf);
	if (!pl || CFGetTypeID(pl) != CFDictionaryGetTypeID()) {
		if (pl) CFRelease(pl);
		return NULL;
	}
	return (CFDictionaryRef)pl;
}

static int plist_get_str(CFDictionaryRef dict, CFStringRef key, char *out, size_t outsz)
{
	CFTypeRef v = CFDictionaryGetValue(dict, key);
	if (!v || CFGetTypeID(v) != CFStringGetTypeID())
		return -1;
	return CFStringGetCString((CFStringRef)v, out, (CFIndex)outsz, kCFStringEncodingUTF8) ? 0 : -1;
}

/* Recursively inspect & ad-hoc sign every Mach-O inside bundle_dir */
static int sign_bundle_machos(const char *dir, const char *bundle_id, int *signed_cnt)
{
	char effective_bid[256];
	snprintf(effective_bid, sizeof(effective_bid), "%s", bundle_id);
	char info_path[PATH_MAX];
	snprintf(info_path, sizeof(info_path), "%s/Info.plist", dir);
	CFDictionaryRef dir_info = read_plist_dict(info_path);
	if (dir_info) {
		char sub_bid[256] = {0};
		if (plist_get_str(dir_info, CFSTR("CFBundleIdentifier"), sub_bid, sizeof(sub_bid)) == 0 && sub_bid[0])
			snprintf(effective_bid, sizeof(effective_bid), "%s", sub_bid);
		CFRelease(dir_info);
	}

	DIR *d = opendir(dir);
	if (!d)
		return -1;
	struct dirent *de;
	while ((de = readdir(d)) != NULL) {
		if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0)
			continue;
		char p[PATH_MAX];
		snprintf(p, sizeof(p), "%s/%s", dir, de->d_name);
		struct stat st;
		if (lstat(p, &st) < 0)
			continue;
		if (S_ISLNK(st.st_mode))
			continue;
		if (S_ISDIR(st.st_mode)) {
			if (sign_bundle_machos(p, effective_bid, signed_cnt) < 0) {
				closedir(d);
				return -1;
			}
			continue;
		}
		if (!S_ISREG(st.st_mode))
			continue;
		if (macho_is_macho(p) == 1) {
			int enc = 0;
			char err[256] = {0};
			if (macho_check_encrypted(p, &enc, err, sizeof(err)) < 0) {
				fprintf(stderr, "Blad sprawdzania Mach-O %s: %s\n", de->d_name, err);
				closedir(d);
				return -1;
			}
			if (enc) {
				fprintf(stderr, "BLAD: '%s' jest zaszyfrowany FairPlay (cryptid=1). Uzyj odszyfrowanego pliku .ipa.\n", de->d_name);
				closedir(d);
				return -2;
			}
			if (macho_adhoc_sign(p, effective_bid, err, sizeof(err)) < 0) {
				fprintf(stderr, "Blad podpisywania %s: %s\n", de->d_name, err);
				closedir(d);
				return -1;
			}
			chmod(p, (st.st_mode & 0777u) | 0755u);
			(*signed_cnt)++;
		}
	}
	closedir(d);
	return 0;
}

/* Recursive copy to destination (avoiding EXDEV between /tmp and /Applications) */
static int copy_tree(const char *src, const char *dst)
{
	struct stat st;
	if (lstat(src, &st) < 0)
		return -1;
	if (S_ISLNK(st.st_mode)) {
		char target[PATH_MAX];
		ssize_t n = readlink(src, target, sizeof(target) - 1);
		if (n < 0)
			return -1;
		target[n] = '\0';
		if (symlink(target, dst) < 0)
			return -1;
		lchown(dst, ROOT_UID, ADMIN_GID);
		return 0;
	}
	if (S_ISDIR(st.st_mode)) {
		if (mkdir(dst, (st.st_mode & 0777u) | 0755u) < 0 && errno != EEXIST)
			return -1;
		chown(dst, ROOT_UID, ADMIN_GID);
		DIR *d = opendir(src);
		if (!d)
			return -1;
		struct dirent *de;
		while ((de = readdir(d)) != NULL) {
			if (strcmp(de->d_name, ".") == 0 || strcmp(de->d_name, "..") == 0)
				continue;
			char ssub[PATH_MAX], dsub[PATH_MAX];
			snprintf(ssub, sizeof(ssub), "%s/%s", src, de->d_name);
			snprintf(dsub, sizeof(dsub), "%s/%s", dst, de->d_name);
			if (copy_tree(ssub, dsub) < 0) {
				closedir(d);
				return -1;
			}
		}
		closedir(d);
		return 0;
	}
	if (S_ISREG(st.st_mode)) {
		int in = open(src, O_RDONLY);
		if (in < 0)
			return -1;
		int out = open(dst, O_WRONLY | O_CREAT | O_TRUNC, st.st_mode & 0777u);
		if (out < 0) {
			close(in);
			return -1;
		}
		uint8_t buf[65536];
		ssize_t r;
		while ((r = read(in, buf, sizeof(buf))) > 0) {
			if (write_exact(out, buf, (size_t)r) < 0) {
				close(in);
				close(out);
				return -1;
			}
		}
		fchmod(out, st.st_mode & 0777u);
		fchown(out, ROOT_UID, ADMIN_GID);
		close(in);
		close(out);
		return r < 0 ? -1 : 0;
	}
	return 0;
}

static int run_lsreg_rebuild(void)
{
	printf("Rejestrowanie aplikacji w systemie (lsreg -r)...\n");
	fflush(stdout);
	pid_t p = fork();
	if (p < 0) {
		perror("fork");
		return -1;
	}
	if (p == 0) {
		execl(LSREG_BIN, LSREG_BIN, "-r", (char *)NULL);
		perror(LSREG_BIN);
		_exit(127);
	}
	int st = 0;
	if (waitpid(p, &st, 0) < 0)
		return -1;
	int rc = WIFEXITED(st) ? WEXITSTATUS(st) : 1;
	if (rc != 0)
		fprintf(stderr, "lsreg -r zakonczyl sie kodem %d\n", rc);
	return rc == 0 ? 0 : -1;
}

static int cmd_install(const char *ipa_path)
{
	char workdir[] = "/tmp/sunfish-ipa-XXXXXX";
	if (!mkdtemp(workdir)) {
		perror("mkdtemp");
		return 1;
	}

	char app_name[256] = {0};
	printf("Rozpakowywanie archiwum .ipa...\n");
	fflush(stdout);
	if (extract_ipa(ipa_path, workdir, app_name, sizeof(app_name)) < 0) {
		rm_rf(workdir);
		return 1;
	}

	char src_app[PATH_MAX], info_path[PATH_MAX];
	snprintf(src_app, sizeof(src_app), "%s/Payload/%s", workdir, app_name);
	snprintf(info_path, sizeof(info_path), "%s/Info.plist", src_app);

	CFDictionaryRef info = read_plist_dict(info_path);
	if (!info) {
		fprintf(stderr, "Brak lub uszkodzony Info.plist w %s\n", app_name);
		rm_rf(workdir);
		return 1;
	}
	char bundle_id[256] = {0}, exec_name[256] = {0}, min_os[64] = {0};
	if (plist_get_str(info, CFSTR("CFBundleIdentifier"), bundle_id, sizeof(bundle_id)) < 0 ||
	    plist_get_str(info, CFSTR("CFBundleExecutable"), exec_name, sizeof(exec_name)) < 0) {
		CFRelease(info);
		fprintf(stderr, "Info.plist nie zawiera CFBundleIdentifier lub CFBundleExecutable.\n");
		rm_rf(workdir);
		return 1;
	}
	if (plist_get_str(info, CFSTR("MinimumOSVersion"), min_os, sizeof(min_os)) == 0 && atoi(min_os) > 16) {
		printf("Ostrzezenie: aplikacja wymaga iOS %s (urzadzenie ma iOS 16.7.16) - moze sie nie uruchomic.\n", min_os);
		fflush(stdout);
	}
	CFRelease(info);

	printf("Aplikacja: %s (%s)\nSprawdzanie szyfrowania i podpisywanie ad-hoc...\n", app_name, bundle_id);
	fflush(stdout);

	int signed_cnt = 0;
	int sret = sign_bundle_machos(src_app, bundle_id, &signed_cnt);
	if (sret < 0) {
		rm_rf(workdir);
		return sret == -2 ? 2 : 1;
	}
	if (signed_cnt == 0) {
		fprintf(stderr, "Nie znaleziono zadnych binarnych plikow ARM64 Mach-O w aplikacji.\n");
		rm_rf(workdir);
		return 1;
	}
	printf("Podpisano %d plikow Mach-O.\n", signed_cnt);
	fflush(stdout);

	char main_exec[PATH_MAX];
	snprintf(main_exec, sizeof(main_exec), "%s/%s", src_app, exec_name);
	chmod(main_exec, 0755);

	char dest_app[PATH_MAX], marker[PATH_MAX], stage_app[PATH_MAX];
	snprintf(dest_app, sizeof(dest_app), "%s/%s", APPS_DIR, app_name);
	snprintf(marker, sizeof(marker), "%s/%s", dest_app, MARKER_FILE);
	if (access(dest_app, F_OK) == 0 && access(marker, F_OK) != 0) {
		fprintf(stderr, "Odmowa nadpisania systemowej aplikacji %s.\n", dest_app);
		rm_rf(workdir);
		return 1;
	}

	snprintf(stage_app, sizeof(stage_app), "%s/.staging-%s-%d", APPS_DIR, app_name, (int)getpid());
	rm_rf(stage_app);
	if (copy_tree(src_app, stage_app) < 0) {
		fprintf(stderr, "Blad kopiowania aplikacji do %s: %s\n", APPS_DIR, strerror(errno));
		rm_rf(stage_app);
		rm_rf(workdir);
		return 1;
	}
	rm_rf(workdir);

	char stage_marker[PATH_MAX];
	snprintf(stage_marker, sizeof(stage_marker), "%s/%s", stage_app, MARKER_FILE);
	int mfd = open(stage_marker, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	if (mfd >= 0) {
		dprintf(mfd, "%s\n", bundle_id);
		fchown(mfd, ROOT_UID, ADMIN_GID);
		close(mfd);
	}

	if (access(dest_app, F_OK) == 0)
		rm_rf(dest_app);
	if (rename(stage_app, dest_app) < 0) {
		fprintf(stderr, "Blad przenoszenia %s -> %s: %s\n", stage_app, dest_app, strerror(errno));
		rm_rf(stage_app);
		return 1;
	}

	if (run_lsreg_rebuild() < 0)
		return 1;

	printf("SUKCES: Zainstalowano %s (%s).\n", app_name, bundle_id);
	return 0;
}

static int cmd_uninstall(const char *app_name)
{
	if (!app_name || !app_name[0] || strchr(app_name, '/') || strstr(app_name, "..")) {
		fprintf(stderr, "Nieprawidlowa nazwa aplikacji.\n");
		return 2;
	}
	size_t len = strlen(app_name);
	if (len < 5 || strcmp(app_name + len - 4, ".app") != 0) {
		fprintf(stderr, "Nazwa musi konczyc sie na .app\n");
		return 2;
	}
	char dest_app[PATH_MAX], marker[PATH_MAX];
	snprintf(dest_app, sizeof(dest_app), "%s/%s", APPS_DIR, app_name);
	snprintf(marker, sizeof(marker), "%s/%s", dest_app, MARKER_FILE);
	if (access(marker, F_OK) != 0) {
		fprintf(stderr, "Aplikacja %s nie zostala zainstalowana przez IPAInstaller (ochrona aplikacji systemowych).\n", app_name);
		return 1;
	}
	if (rm_rf(dest_app) < 0) {
		fprintf(stderr, "Blad usuwania %s: %s\n", dest_app, strerror(errno));
		return 1;
	}
	if (run_lsreg_rebuild() < 0)
		return 1;
	printf("Usunieto %s.\n", app_name);
	return 0;
}

static int cmd_list(void)
{
	DIR *d = opendir(APPS_DIR);
	if (!d)
		return 1;
	struct dirent *de;
	while ((de = readdir(d)) != NULL) {
		size_t n = strlen(de->d_name);
		if (n < 5 || strcmp(de->d_name + n - 4, ".app") != 0)
			continue;
		char marker[PATH_MAX], info_path[PATH_MAX];
		snprintf(marker, sizeof(marker), "%s/%s/%s", APPS_DIR, de->d_name, MARKER_FILE);
		if (access(marker, F_OK) != 0)
			continue;
		snprintf(info_path, sizeof(info_path), "%s/%s/Info.plist", APPS_DIR, de->d_name);
		char bid[256] = "(nieznane)", dname[256] = "", ver[128] = "";
		CFDictionaryRef info = read_plist_dict(info_path);
		if (info) {
			plist_get_str(info, CFSTR("CFBundleIdentifier"), bid, sizeof(bid));
			if (plist_get_str(info, CFSTR("CFBundleDisplayName"), dname, sizeof(dname)) < 0)
				plist_get_str(info, CFSTR("CFBundleName"), dname, sizeof(dname));
			if (plist_get_str(info, CFSTR("CFBundleShortVersionString"), ver, sizeof(ver)) < 0)
				plist_get_str(info, CFSTR("CFBundleVersion"), ver, sizeof(ver));
			CFRelease(info);
		}
		if (!dname[0])
			snprintf(dname, sizeof(dname), "%s", de->d_name);
		printf("%s\t%s\t%s\t%s\n", de->d_name, bid, dname, ver);
	}
	closedir(d);
	return 0;
}

int main(int argc, char **argv)
{
	if (argc < 2) {
		fprintf(stderr, "uzycie: ipa-helper install FILE.ipa | uninstall App.app | list | refresh\n");
		return 2;
	}
	if (strcmp(argv[1], "list") == 0)
		return cmd_list();
	if (setgid(0) != 0 || setuid(0) != 0) {
		perror("setuid(0) (brak uprawnien root na ipa-helper?)");
		return 1;
	}
	if (strcmp(argv[1], "install") == 0 && argc == 3)
		return cmd_install(argv[2]);
	if (strcmp(argv[1], "uninstall") == 0 && argc == 3)
		return cmd_uninstall(argv[2]);
	if (strcmp(argv[1], "refresh") == 0 && argc == 2)
		return run_lsreg_rebuild() < 0 ? 1 : 0;
	fprintf(stderr, "uzycie: ipa-helper install FILE.ipa | uninstall App.app | list | refresh\n");
	return 2;
}
