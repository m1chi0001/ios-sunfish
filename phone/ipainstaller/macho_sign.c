#include "macho_sign.h"

#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
static void sha256_buf(const void *data, size_t len, uint8_t out[32])
{
	CC_SHA256(data, (CC_LONG)len, out);
}
#else
#include <openssl/evp.h>
static void sha256_buf(const void *data, size_t len, uint8_t out[32])
{
	unsigned int olen = 0;
	EVP_MD_CTX *ctx = EVP_MD_CTX_new();
	EVP_DigestInit_ex(ctx, EVP_sha256(), NULL);
	EVP_DigestUpdate(ctx, data, len);
	EVP_DigestFinal_ex(ctx, out, &olen);
	EVP_MD_CTX_free(ctx);
}
#endif

/* Mach-O & CodeSignature constants (endian-independent / explicitly parsed) */
#define MO_MH_MAGIC_64             0xfeedfacfu
#define MO_FAT_MAGIC               0xcafebabeu
#define MO_FAT_CIGAM               0xbebafecau
#define MO_FAT_MAGIC_64            0xcafebabfu
#define MO_FAT_CIGAM_64            0xbfbafecau

#define MO_CPU_TYPE_ARM64          0x0100000cu
#define MO_MH_EXECUTE              2u

#define MO_LC_SYMTAB               0x02u
#define MO_LC_DYSYMTAB             0x0bu
#define MO_LC_SEGMENT_64           0x19u
#define MO_LC_CODE_SIGNATURE       0x1du
#define MO_LC_ENCRYPTION_INFO      0x21u
#define MO_LC_DYLD_INFO            0x22u
#define MO_LC_DYLD_INFO_ONLY       0x80000022u
#define MO_LC_FUNCTION_STARTS      0x26u
#define MO_LC_DATA_IN_CODE         0x29u
#define MO_LC_ENCRYPTION_INFO_64   0x2cu
#define MO_LC_DYLIB_CODE_SIGN_DRS  0x2bu
#define MO_LC_LINKER_OPTIMIZATION_HINT 0x2eu
#define MO_LC_DYLD_EXPORTS_TRIE    0x80000033u
#define MO_LC_DYLD_CHAINED_FIXUPS  0x80000034u

#define MO_CSMAGIC_CODEDIRECTORY   0xfade0c02u
#define MO_CSMAGIC_EMBEDDED_SIG    0xfade0cc0u
#define MO_CSMAGIC_EMBEDDED_ENTS   0xfade7171u
#define MO_CSSLOT_CODEDIRECTORY    0u
#define MO_CSSLOT_ENTITLEMENTS     5u
#define MO_CS_ADHOC                0x00000002u
#define MO_CS_CD_VERSION           0x00020400u
#define MO_CS_EXECSEG_MAIN_BINARY  1ULL

#pragma pack(push, 1)
struct mo_fat_header {
	uint32_t magic;
	uint32_t nfat_arch;
};
struct mo_fat_arch {
	uint32_t cputype;
	uint32_t cpusubtype;
	uint32_t offset;
	uint32_t size;
	uint32_t align;
};
struct mo_fat_arch_64 {
	uint32_t cputype;
	uint32_t cpusubtype;
	uint64_t offset;
	uint64_t size;
	uint32_t align;
	uint32_t reserved;
};
struct mo_mach_header_64 {
	uint32_t magic;
	uint32_t cputype;
	uint32_t cpusubtype;
	uint32_t filetype;
	uint32_t ncmds;
	uint32_t sizeofcmds;
	uint32_t flags;
	uint32_t reserved;
};
struct mo_load_command {
	uint32_t cmd;
	uint32_t cmdsize;
};
struct mo_segment_command_64 {
	uint32_t cmd;
	uint32_t cmdsize;
	char segname[16];
	uint64_t vmaddr;
	uint64_t vmsize;
	uint64_t fileoff;
	uint64_t filesize;
	uint32_t maxprot;
	uint32_t initprot;
	uint32_t nsects;
	uint32_t flags;
};
struct mo_section_64 {
	char sectname[16];
	char segname[16];
	uint64_t addr;
	uint64_t size;
	uint32_t offset;
	uint32_t align;
	uint32_t reloff;
	uint32_t nreloc;
	uint32_t flags;
	uint32_t reserved1;
	uint32_t reserved2;
	uint32_t reserved3;
};
struct mo_linkedit_data_command {
	uint32_t cmd;
	uint32_t cmdsize;
	uint32_t dataoff;
	uint32_t datasize;
};
struct mo_encryption_info_command {
	uint32_t cmd;
	uint32_t cmdsize;
	uint32_t cryptoff;
	uint32_t cryptsize;
	uint32_t cryptid;
};
struct mo_encryption_info_command_64 {
	uint32_t cmd;
	uint32_t cmdsize;
	uint32_t cryptoff;
	uint32_t cryptsize;
	uint32_t cryptid;
	uint32_t pad;
};
struct mo_symtab_command {
	uint32_t cmd;
	uint32_t cmdsize;
	uint32_t symoff;
	uint32_t nsyms;
	uint32_t stroff;
	uint32_t strsize;
};
struct mo_dysymtab_command {
	uint32_t cmd;
	uint32_t cmdsize;
	uint32_t ilocalsym;
	uint32_t nlocalsym;
	uint32_t iextdefsym;
	uint32_t nextdefsym;
	uint32_t iundefsym;
	uint32_t nundefsym;
	uint32_t tocoff;
	uint32_t ntoc;
	uint32_t modtaboff;
	uint32_t nmodtab;
	uint32_t extrefsymoff;
	uint32_t nextrefsyms;
	uint32_t indirectsymoff;
	uint32_t nindirectsyms;
	uint32_t extreloff;
	uint32_t nextrel;
	uint32_t locreloff;
	uint32_t nlocrel;
};
struct mo_dyld_info_command {
	uint32_t cmd;
	uint32_t cmdsize;
	uint32_t rebase_off;
	uint32_t rebase_size;
	uint32_t bind_off;
	uint32_t bind_size;
	uint32_t weak_bind_off;
	uint32_t weak_bind_size;
	uint32_t lazy_bind_off;
	uint32_t lazy_bind_size;
	uint32_t export_off;
	uint32_t export_size;
};
struct mo_cs_blob_index {
	uint32_t type;
	uint32_t offset;
};
struct mo_cs_superblob {
	uint32_t magic;
	uint32_t length;
	uint32_t count;
};
struct mo_cs_codedirectory {
	uint32_t magic;
	uint32_t length;
	uint32_t version;
	uint32_t flags;
	uint32_t hashOffset;
	uint32_t identOffset;
	uint32_t nSpecialSlots;
	uint32_t nCodeSlots;
	uint32_t codeLimit;
	uint8_t hashSize;
	uint8_t hashType;
	uint8_t platform;
	uint8_t pageSize;
	uint32_t spare2;
	uint32_t scatterOffset;
	uint32_t teamOffset;
	uint32_t spare3;
	uint64_t codeLimit64;
	uint64_t execSegBase;
	uint64_t execSegLimit;
	uint64_t execSegFlags;
};
#pragma pack(pop)

static uint32_t bswap32(uint32_t v)
{
	return ((v & 0xff000000u) >> 24) |
	       ((v & 0x00ff0000u) >> 8) |
	       ((v & 0x0000ff00u) << 8) |
	       ((v & 0x000000ffu) << 24);
}

static uint64_t bswap64(uint64_t v)
{
	return ((uint64_t)bswap32((uint32_t)(v & 0xffffffffu)) << 32) |
	       bswap32((uint32_t)(v >> 32));
}

static uint32_t be32(uint32_t v)
{
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
	return v;
#else
	return bswap32(v);
#endif
}

static uint64_t be64(uint64_t v)
{
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
	return v;
#else
	return bswap64(v);
#endif
}

static void set_err(char *errbuf, size_t errsz, const char *fmt, ...)
{
	va_list ap;
	if (!errbuf || errsz == 0)
		return;
	va_start(ap, fmt);
	vsnprintf(errbuf, errsz, fmt, ap);
	va_end(ap);
}

static int read_exact_at(int fd, void *buf, size_t len, uint64_t off)
{
	size_t done = 0;
	while (done < len) {
		ssize_t r = pread(fd, (char *)buf + done, len - done, (off_t)(off + done));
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

/* Note: FAT headers use big-endian; Java .class files also start with 0xcafebabe! */
static int find_arm64_slice_fd(int fd, uint64_t file_size, uint64_t *slice_off, uint64_t *slice_size, int *is_fat)
{
	uint32_t magic = 0;
	*is_fat = 0;
	if (file_size < sizeof(struct mo_mach_header_64))
		return 0;
	if (read_exact_at(fd, &magic, sizeof(magic), 0) < 0)
		return -1;
	if (magic == MO_MH_MAGIC_64) {
		*slice_off = 0;
		*slice_size = file_size;
		return 1;
	}
	if (magic == MO_FAT_CIGAM || magic == MO_FAT_MAGIC || magic == MO_FAT_CIGAM_64 || magic == MO_FAT_MAGIC_64) {
		struct mo_fat_header fh;
		uint32_t narch;
		int is64 = (magic == MO_FAT_CIGAM_64 || magic == MO_FAT_MAGIC_64);
		if (read_exact_at(fd, &fh, sizeof(fh), 0) < 0)
			return -1;
		narch = be32(fh.nfat_arch);
		/* Java class files have version >= 45 in what would be nfat_arch, never a valid tiny nfat_arch unless <= 32 */
		if (narch == 0 || narch > 32)
			return 0;
		size_t arch_sz = is64 ? sizeof(struct mo_fat_arch_64) : sizeof(struct mo_fat_arch);
		if (sizeof(fh) + (uint64_t)narch * arch_sz > file_size)
			return 0;
		for (uint32_t i = 0; i < narch; i++) {
			uint32_t cputype = 0;
			uint64_t off = 0, sz = 0;
			if (is64) {
				struct mo_fat_arch_64 a;
				if (read_exact_at(fd, &a, sizeof(a), sizeof(fh) + i * sizeof(a)) < 0)
					return -1;
				cputype = be32(a.cputype);
				off = be64(a.offset);
				sz = be64(a.size);
			} else {
				struct mo_fat_arch a;
				if (read_exact_at(fd, &a, sizeof(a), sizeof(fh) + i * sizeof(a)) < 0)
					return -1;
				cputype = be32(a.cputype);
				off = be32(a.offset);
				sz = be32(a.size);
			}
			if (off <= file_size && sz <= file_size - off && cputype == MO_CPU_TYPE_ARM64) {
				*slice_off = off;
				*slice_size = sz;
				*is_fat = 1;
				return 1;
			}
		}
		return 0;
	}
	return 0;
}

int macho_is_macho(const char *path)
{
	struct stat st;
	int fd = open(path, O_RDONLY);
	if (fd < 0)
		return -1;
	if (fstat(fd, &st) < 0 || !S_ISREG(st.st_mode)) {
		close(fd);
		return 0;
	}
	uint64_t off = 0, sz = 0;
	int is_fat = 0;
	int r = find_arm64_slice_fd(fd, (uint64_t)st.st_size, &off, &sz, &is_fat);
	close(fd);
	return r;
}

int macho_check_encrypted(const char *path, int *is_encrypted, char *errbuf, size_t errsz)
{
	struct stat st;
	*is_encrypted = 0;
	int fd = open(path, O_RDONLY);
	if (fd < 0) {
		set_err(errbuf, errsz, "cannot open %s: %s", path, strerror(errno));
		return -1;
	}
	if (fstat(fd, &st) < 0) {
		set_err(errbuf, errsz, "stat failed on %s: %s", path, strerror(errno));
		close(fd);
		return -1;
	}
	uint64_t slice_off = 0, slice_sz = 0;
	int is_fat = 0;
	int ism = find_arm64_slice_fd(fd, (uint64_t)st.st_size, &slice_off, &slice_sz, &is_fat);
	if (ism <= 0) {
		close(fd);
		return ism < 0 ? -1 : 0;
	}
	if (slice_sz < sizeof(struct mo_mach_header_64)) {
		close(fd);
		set_err(errbuf, errsz, "truncated Mach-O header");
		return -1;
	}
	struct mo_mach_header_64 hdr;
	if (read_exact_at(fd, &hdr, sizeof(hdr), slice_off) < 0) {
		close(fd);
		set_err(errbuf, errsz, "failed reading Mach-O header");
		return -1;
	}
	if (hdr.magic != MO_MH_MAGIC_64) {
		close(fd);
		return 0;
	}
	if ((uint64_t)sizeof(hdr) + hdr.sizeofcmds > slice_sz) {
		close(fd);
		set_err(errbuf, errsz, "corrupt load commands size");
		return -1;
	}
	uint8_t *cmds = malloc(hdr.sizeofcmds ? hdr.sizeofcmds : 1);
	if (!cmds) {
		close(fd);
		set_err(errbuf, errsz, "out of memory");
		return -1;
	}
	if (hdr.sizeofcmds > 0 && read_exact_at(fd, cmds, hdr.sizeofcmds, slice_off + sizeof(hdr)) < 0) {
		free(cmds);
		close(fd);
		set_err(errbuf, errsz, "failed reading load commands");
		return -1;
	}
	close(fd);

	uint32_t off = 0;
	for (uint32_t i = 0; i < hdr.ncmds; i++) {
		if (off + sizeof(struct mo_load_command) > hdr.sizeofcmds)
			break;
		const struct mo_load_command *lc = (const struct mo_load_command *)(cmds + off);
		if (lc->cmdsize < sizeof(struct mo_load_command) || off + lc->cmdsize > hdr.sizeofcmds)
			break;
		if (lc->cmd == MO_LC_ENCRYPTION_INFO && lc->cmdsize >= sizeof(struct mo_encryption_info_command)) {
			const struct mo_encryption_info_command *ei = (const struct mo_encryption_info_command *)lc;
			if (ei->cryptid != 0)
				*is_encrypted = 1;
		} else if (lc->cmd == MO_LC_ENCRYPTION_INFO_64 && lc->cmdsize >= sizeof(struct mo_encryption_info_command_64)) {
			const struct mo_encryption_info_command_64 *ei = (const struct mo_encryption_info_command_64 *)lc;
			if (ei->cryptid != 0)
				*is_encrypted = 1;
		}
		off += lc->cmdsize;
	}
	free(cmds);
	return 0;
}

static int copy_fd_range(int in_fd, uint64_t off, uint64_t len, int out_fd)
{
	uint8_t buf[65536];
	uint64_t left = len;
	uint64_t pos = off;
	while (left > 0) {
		size_t chunk = left > sizeof(buf) ? sizeof(buf) : (size_t)left;
		if (read_exact_at(in_fd, buf, chunk, pos) < 0)
			return -1;
		if (write_exact(out_fd, buf, chunk) < 0)
			return -1;
		pos += chunk;
		left -= chunk;
	}
	return 0;
}

static uint64_t max2_u64(uint64_t a, uint64_t b)
{
	return a > b ? a : b;
}

static void track_linkedit_end(uint32_t off, uint32_t sz, uint64_t *max_end)
{
	if (sz > 0)
		*max_end = max2_u64(*max_end, (uint64_t)off + sz);
}

static int extract_existing_entitlements(int fd, uint64_t cs_off, uint32_t cs_size, uint64_t file_size,
					 uint8_t **ent_out, uint32_t *ent_len_out)
{
	*ent_out = NULL;
	*ent_len_out = 0;
	if (cs_size < sizeof(struct mo_cs_superblob) || cs_off > file_size || cs_size > file_size - cs_off)
		return 0;
	if (cs_size > 16u * 1024u * 1024u)
		return 0;
	uint8_t *blob = malloc(cs_size);
	if (!blob)
		return -1;
	if (read_exact_at(fd, blob, cs_size, cs_off) < 0) {
		free(blob);
		return 0;
	}
	const struct mo_cs_superblob *sb = (const struct mo_cs_superblob *)blob;
	if (be32(sb->magic) != MO_CSMAGIC_EMBEDDED_SIG) {
		free(blob);
		return 0;
	}
	uint32_t total = be32(sb->length);
	uint32_t count = be32(sb->count);
	if (total > cs_size || count > 64 ||
	    sizeof(*sb) + (uint64_t)count * sizeof(struct mo_cs_blob_index) > total) {
		free(blob);
		return 0;
	}
	const struct mo_cs_blob_index *idx = (const struct mo_cs_blob_index *)(blob + sizeof(*sb));
	for (uint32_t i = 0; i < count; i++) {
		uint32_t type = be32(idx[i].type);
		uint32_t off = be32(idx[i].offset);
		if (type == MO_CSSLOT_ENTITLEMENTS && off + 8 <= total) {
			uint32_t emagic = be32(*(const uint32_t *)(blob + off));
			uint32_t elen = be32(*(const uint32_t *)(blob + off + 4));
			if (emagic == MO_CSMAGIC_EMBEDDED_ENTS && elen >= 8 && elen <= total - off) {
				uint8_t *copy = malloc(elen);
				if (!copy) {
					free(blob);
					return -1;
				}
				memcpy(copy, blob + off, elen);
				*ent_out = copy;
				*ent_len_out = elen;
				break;
			}
		}
	}
	free(blob);
	return 0;
}

int macho_adhoc_sign(const char *path, const char *ident, char *errbuf, size_t errsz)
{
	struct stat st;
	int in_fd = open(path, O_RDONLY);
	if (in_fd < 0) {
		set_err(errbuf, errsz, "open %s: %s", path, strerror(errno));
		return -1;
	}
	if (fstat(in_fd, &st) < 0 || !S_ISREG(st.st_mode)) {
		set_err(errbuf, errsz, "not a regular file: %s", path);
		close(in_fd);
		return -1;
	}
	mode_t orig_mode = st.st_mode;
	uint64_t slice_off = 0, slice_sz = 0;
	int is_fat = 0;
	int ism = find_arm64_slice_fd(in_fd, (uint64_t)st.st_size, &slice_off, &slice_sz, &is_fat);
	if (ism <= 0) {
		close(in_fd);
		set_err(errbuf, errsz, "no ARM64 Mach-O slice in %s", path);
		return -1;
	}
	if (slice_sz < sizeof(struct mo_mach_header_64)) {
		close(in_fd);
		set_err(errbuf, errsz, "truncated Mach-O slice");
		return -1;
	}

	/* If FAT, materialize thin ARM64 copy first so header/offsets stay simple & native */
	char thin_tmp[1024] = {0};
	if (is_fat) {
		snprintf(thin_tmp, sizeof(thin_tmp), "%s.thin.XXXXXX", path);
		int tfd = mkstemp(thin_tmp);
		if (tfd < 0) {
			set_err(errbuf, errsz, "mkstemp failed: %s", strerror(errno));
			close(in_fd);
			return -1;
		}
		if (copy_fd_range(in_fd, slice_off, slice_sz, tfd) < 0) {
			close(tfd);
			unlink(thin_tmp);
			close(in_fd);
			set_err(errbuf, errsz, "failed thinning FAT Mach-O");
			return -1;
		}
		close(in_fd);
		in_fd = tfd;
		if (fstat(in_fd, &st) < 0) {
			close(in_fd);
			unlink(thin_tmp);
			set_err(errbuf, errsz, "fstat thin copy failed");
			return -1;
		}
	}

	uint64_t file_size = (uint64_t)st.st_size;
	struct mo_mach_header_64 hdr;
	if (read_exact_at(in_fd, &hdr, sizeof(hdr), 0) < 0 || hdr.magic != MO_MH_MAGIC_64) {
		close(in_fd);
		if (thin_tmp[0]) unlink(thin_tmp);
		set_err(errbuf, errsz, "not an ARM64 Mach-O");
		return -1;
	}
	if ((uint64_t)sizeof(hdr) + hdr.sizeofcmds > file_size) {
		close(in_fd);
		if (thin_tmp[0]) unlink(thin_tmp);
		set_err(errbuf, errsz, "invalid sizeofcmds");
		return -1;
	}

	uint32_t alloc_cmds = hdr.sizeofcmds + sizeof(struct mo_linkedit_data_command);
	uint8_t *cmds = calloc(1, alloc_cmds);
	if (!cmds) {
		close(in_fd);
		if (thin_tmp[0]) unlink(thin_tmp);
		set_err(errbuf, errsz, "out of memory");
		return -1;
	}
	if (hdr.sizeofcmds > 0 && read_exact_at(in_fd, cmds, hdr.sizeofcmds, sizeof(hdr)) < 0) {
		free(cmds);
		close(in_fd);
		if (thin_tmp[0]) unlink(thin_tmp);
		set_err(errbuf, errsz, "failed reading load commands");
		return -1;
	}

	int text_idx = -1, linkedit_idx = -1, cs_idx = -1;
	uint64_t text_fileoff = 0, text_filesize = 0;
	uint64_t linkedit_fileoff = 0;
	uint64_t min_sect_off = UINT64_MAX;
	uint64_t max_other_linkedit = 0;
	uint32_t old_cs_off = 0, old_cs_size = 0;
	uint32_t off = 0;

	for (uint32_t i = 0; i < hdr.ncmds; i++) {
		if (off + sizeof(struct mo_load_command) > hdr.sizeofcmds) {
			free(cmds);
			close(in_fd);
			if (thin_tmp[0]) unlink(thin_tmp);
			set_err(errbuf, errsz, "load command overflow");
			return -1;
		}
		struct mo_load_command *lc = (struct mo_load_command *)(cmds + off);
		if (lc->cmdsize < sizeof(struct mo_load_command) || off + lc->cmdsize > hdr.sizeofcmds) {
			free(cmds);
			close(in_fd);
			if (thin_tmp[0]) unlink(thin_tmp);
			set_err(errbuf, errsz, "bad load command size");
			return -1;
		}
		if (lc->cmd == MO_LC_SEGMENT_64 && lc->cmdsize >= sizeof(struct mo_segment_command_64)) {
			const struct mo_segment_command_64 *seg = (const struct mo_segment_command_64 *)lc;
			if (strncmp(seg->segname, "__TEXT", 16) == 0) {
				text_idx = (int)off;
				text_fileoff = seg->fileoff;
				text_filesize = seg->filesize;
			} else if (strncmp(seg->segname, "__LINKEDIT", 16) == 0) {
				linkedit_idx = (int)off;
				linkedit_fileoff = seg->fileoff;
			}
			uint32_t sect_off = off + sizeof(struct mo_segment_command_64);
			for (uint32_t s = 0; s < seg->nsects; s++) {
				if (sect_off + sizeof(struct mo_section_64) > off + lc->cmdsize)
					break;
				const struct mo_section_64 *sec = (const struct mo_section_64 *)(cmds + sect_off);
				if (sec->offset != 0 && (uint64_t)sec->offset < min_sect_off)
					min_sect_off = sec->offset;
				sect_off += sizeof(struct mo_section_64);
			}
		} else if (lc->cmd == MO_LC_CODE_SIGNATURE && lc->cmdsize >= sizeof(struct mo_linkedit_data_command)) {
			const struct mo_linkedit_data_command *cs = (const struct mo_linkedit_data_command *)lc;
			cs_idx = (int)off;
			old_cs_off = cs->dataoff;
			old_cs_size = cs->datasize;
		} else if (lc->cmd == MO_LC_SYMTAB && lc->cmdsize >= sizeof(struct mo_symtab_command)) {
			const struct mo_symtab_command *stcmd = (const struct mo_symtab_command *)lc;
			if (stcmd->nsyms > 0)
				max_other_linkedit = max2_u64(max_other_linkedit, (uint64_t)stcmd->symoff + (uint64_t)stcmd->nsyms * 16u);
			track_linkedit_end(stcmd->stroff, stcmd->strsize, &max_other_linkedit);
		} else if (lc->cmd == MO_LC_DYSYMTAB && lc->cmdsize >= sizeof(struct mo_dysymtab_command)) {
			const struct mo_dysymtab_command *d = (const struct mo_dysymtab_command *)lc;
			track_linkedit_end(d->tocoff, d->ntoc * 8u, &max_other_linkedit);
			track_linkedit_end(d->modtaboff, d->nmodtab * 52u, &max_other_linkedit);
			track_linkedit_end(d->extrefsymoff, d->nextrefsyms * 4u, &max_other_linkedit);
			track_linkedit_end(d->indirectsymoff, d->nindirectsyms * 4u, &max_other_linkedit);
			track_linkedit_end(d->extreloff, d->nextrel * 8u, &max_other_linkedit);
			track_linkedit_end(d->locreloff, d->nlocrel * 8u, &max_other_linkedit);
		} else if ((lc->cmd == MO_LC_DYLD_INFO || lc->cmd == MO_LC_DYLD_INFO_ONLY) &&
			   lc->cmdsize >= sizeof(struct mo_dyld_info_command)) {
			const struct mo_dyld_info_command *di = (const struct mo_dyld_info_command *)lc;
			track_linkedit_end(di->rebase_off, di->rebase_size, &max_other_linkedit);
			track_linkedit_end(di->bind_off, di->bind_size, &max_other_linkedit);
			track_linkedit_end(di->weak_bind_off, di->weak_bind_size, &max_other_linkedit);
			track_linkedit_end(di->lazy_bind_off, di->lazy_bind_size, &max_other_linkedit);
			track_linkedit_end(di->export_off, di->export_size, &max_other_linkedit);
		} else if ((lc->cmd == MO_LC_FUNCTION_STARTS || lc->cmd == MO_LC_DATA_IN_CODE ||
			    lc->cmd == MO_LC_DYLIB_CODE_SIGN_DRS || lc->cmd == MO_LC_LINKER_OPTIMIZATION_HINT ||
			    lc->cmd == MO_LC_DYLD_EXPORTS_TRIE || lc->cmd == MO_LC_DYLD_CHAINED_FIXUPS) &&
			   lc->cmdsize >= sizeof(struct mo_linkedit_data_command)) {
			const struct mo_linkedit_data_command *ld = (const struct mo_linkedit_data_command *)lc;
			track_linkedit_end(ld->dataoff, ld->datasize, &max_other_linkedit);
		}
		off += lc->cmdsize;
	}

	if (text_idx < 0 || linkedit_idx < 0) {
		free(cmds);
		close(in_fd);
		if (thin_tmp[0]) unlink(thin_tmp);
		set_err(errbuf, errsz, "missing __TEXT or __LINKEDIT segment");
		return -1;
	}

	uint8_t *ent_blob = NULL;
	uint32_t ent_len = 0;
	if (cs_idx >= 0) {
		if (extract_existing_entitlements(in_fd, old_cs_off, old_cs_size, file_size, &ent_blob, &ent_len) < 0) {
			free(cmds);
			close(in_fd);
			if (thin_tmp[0]) unlink(thin_tmp);
			set_err(errbuf, errsz, "out of memory reading entitlements");
			return -1;
		}
	}

	uint32_t new_sizeofcmds = hdr.sizeofcmds;
	uint32_t new_ncmds = hdr.ncmds;
	if (cs_idx < 0) {
		if ((uint64_t)sizeof(hdr) + hdr.sizeofcmds + sizeof(struct mo_linkedit_data_command) > min_sect_off) {
			free(ent_blob);
			free(cmds);
			close(in_fd);
			if (thin_tmp[0]) unlink(thin_tmp);
			set_err(errbuf, errsz, "no header space for LC_CODE_SIGNATURE");
			return -1;
		}
		cs_idx = (int)hdr.sizeofcmds;
		struct mo_linkedit_data_command *ncs = (struct mo_linkedit_data_command *)(cmds + cs_idx);
		memset(ncs, 0, sizeof(*ncs));
		ncs->cmd = MO_LC_CODE_SIGNATURE;
		ncs->cmdsize = sizeof(*ncs);
		new_ncmds++;
		new_sizeofcmds += sizeof(*ncs);
	}

	uint64_t copy_limit;
	if (old_cs_off >= linkedit_fileoff && old_cs_off <= file_size && old_cs_off >= max_other_linkedit) {
		copy_limit = old_cs_off;
	} else {
		copy_limit = file_size;
	}
	uint64_t code_limit = (copy_limit + 15ULL) & ~15ULL;
	if (code_limit > 0xffffffffULL) {
		free(ent_blob);
		free(cmds);
		close(in_fd);
		if (thin_tmp[0]) unlink(thin_tmp);
		set_err(errbuf, errsz, "binary exceeds 4 GiB limit");
		return -1;
	}

	/* Build CodeDirectory + SuperBlob */
	if (!ident || !ident[0])
		ident = "sunfish.app";
	size_t ident_len = strlen(ident) + 1;
	uint32_t n_special = ent_blob ? MO_CSSLOT_ENTITLEMENTS : 0u;
	uint32_t n_code = (uint32_t)((code_limit + 4095ULL) / 4096ULL);
	uint32_t cd_ident_off = (uint32_t)sizeof(struct mo_cs_codedirectory);
	uint32_t special_start = cd_ident_off + (uint32_t)ident_len;
	/* Align hashes lightly? Apple / ldid do not require alignment past ident, hashOffset = special_start + n_special * 32 */
	uint32_t cd_hash_off = special_start + n_special * 32u;
	uint32_t cd_len = cd_hash_off + n_code * 32u;

	uint32_t blob_count = ent_blob ? 2u : 1u;
	uint32_t sb_hdr_len = (uint32_t)sizeof(struct mo_cs_superblob) + blob_count * (uint32_t)sizeof(struct mo_cs_blob_index);
	uint32_t cd_off_in_sb = sb_hdr_len;
	uint32_t ent_off_in_sb = sb_hdr_len + cd_len;
	uint32_t sig_len = sb_hdr_len + cd_len + (ent_blob ? ent_len : 0u);

	struct mo_segment_command_64 *le = (struct mo_segment_command_64 *)(cmds + linkedit_idx);
	uint64_t new_le_filesz = (code_limit + sig_len) - le->fileoff;
	le->filesize = new_le_filesz;
	le->vmsize = (new_le_filesz + 16383ULL) & ~16383ULL;

	struct mo_linkedit_data_command *cs = (struct mo_linkedit_data_command *)(cmds + cs_idx);
	cs->dataoff = (uint32_t)code_limit;
	cs->datasize = sig_len;

	hdr.ncmds = new_ncmds;
	hdr.sizeofcmds = new_sizeofcmds;

	char out_tmp[1024];
	snprintf(out_tmp, sizeof(out_tmp), "%s.sign.XXXXXX", path);
	int out_fd = mkstemp(out_tmp);
	if (out_fd < 0) {
		free(ent_blob);
		free(cmds);
		close(in_fd);
		if (thin_tmp[0]) unlink(thin_tmp);
		set_err(errbuf, errsz, "mkstemp failed: %s", strerror(errno));
		return -1;
	}

	/* Write updated header + load commands, then copy original bytes up to copy_limit + zero pad to code_limit */
	uint64_t payload_start = (uint64_t)sizeof(hdr) + new_sizeofcmds;
	if (write_exact(out_fd, &hdr, sizeof(hdr)) < 0 ||
	    write_exact(out_fd, cmds, new_sizeofcmds) < 0 ||
	    copy_fd_range(in_fd, payload_start, copy_limit - payload_start, out_fd) < 0) {
		close(out_fd);
		unlink(out_tmp);
		free(ent_blob);
		free(cmds);
		close(in_fd);
		if (thin_tmp[0]) unlink(thin_tmp);
		set_err(errbuf, errsz, "failed writing Mach-O body");
		return -1;
	}
	if (code_limit > copy_limit) {
		uint8_t zeros[16] = {0};
		if (write_exact(out_fd, zeros, (size_t)(code_limit - copy_limit)) < 0) {
			close(out_fd);
			unlink(out_tmp);
			free(ent_blob);
			free(cmds);
			close(in_fd);
			if (thin_tmp[0]) unlink(thin_tmp);
			set_err(errbuf, errsz, "failed padding before signature");
			return -1;
		}
	}
	close(in_fd);
	if (thin_tmp[0]) unlink(thin_tmp);
	free(cmds);

	uint8_t *sig = calloc(1, sig_len);
	if (!sig) {
		close(out_fd);
		unlink(out_tmp);
		free(ent_blob);
		set_err(errbuf, errsz, "out of memory allocating signature");
		return -1;
	}

	struct mo_cs_superblob *sb = (struct mo_cs_superblob *)sig;
	sb->magic = be32(MO_CSMAGIC_EMBEDDED_SIG);
	sb->length = be32(sig_len);
	sb->count = be32(blob_count);
	struct mo_cs_blob_index *bidx = (struct mo_cs_blob_index *)(sig + sizeof(*sb));
	bidx[0].type = be32(MO_CSSLOT_CODEDIRECTORY);
	bidx[0].offset = be32(cd_off_in_sb);
	if (ent_blob) {
		bidx[1].type = be32(MO_CSSLOT_ENTITLEMENTS);
		bidx[1].offset = be32(ent_off_in_sb);
		memcpy(sig + ent_off_in_sb, ent_blob, ent_len);
	}

	struct mo_cs_codedirectory *cd = (struct mo_cs_codedirectory *)(sig + cd_off_in_sb);
	cd->magic = be32(MO_CSMAGIC_CODEDIRECTORY);
	cd->length = be32(cd_len);
	cd->version = be32(MO_CS_CD_VERSION);
	cd->flags = be32(MO_CS_ADHOC);
	cd->hashOffset = be32(cd_hash_off);
	cd->identOffset = be32(cd_ident_off);
	cd->nSpecialSlots = be32(n_special);
	cd->nCodeSlots = be32(n_code);
	cd->codeLimit = be32((uint32_t)code_limit);
	cd->hashSize = 32;
	cd->hashType = 2; /* SHA-256 */
	cd->platform = 0;
	cd->pageSize = 12; /* 4096 */
	cd->execSegBase = be64(text_fileoff);
	cd->execSegLimit = be64(text_filesize);
	cd->execSegFlags = be64(hdr.filetype == MO_MH_EXECUTE ? MO_CS_EXECSEG_MAIN_BINARY : 0ULL);

	memcpy(sig + cd_off_in_sb + cd_ident_off, ident, ident_len);
	if (ent_blob) {
		/* Slot -5 (MO_CSSLOT_ENTITLEMENTS) sits at hashOffset - 5 * 32 */
		uint8_t *slot5 = sig + cd_off_in_sb + cd_hash_off - MO_CSSLOT_ENTITLEMENTS * 32u;
		sha256_buf(ent_blob, ent_len, slot5);
	}
	free(ent_blob);

	/* Compute per-4K page hashes from out_fd [0 .. code_limit) */
	uint8_t page_buf[4096];
	uint8_t *code_hashes = sig + cd_off_in_sb + cd_hash_off;
	for (uint32_t p = 0; p < n_code; p++) {
		uint64_t poff = (uint64_t)p * 4096ULL;
		size_t plen = (code_limit - poff) < 4096ULL ? (size_t)(code_limit - poff) : 4096u;
		if (read_exact_at(out_fd, page_buf, plen, poff) < 0) {
			free(sig);
			close(out_fd);
			unlink(out_tmp);
			set_err(errbuf, errsz, "failed reading Mach-O page %u for hashing", p);
			return -1;
		}
		sha256_buf(page_buf, plen, code_hashes + p * 32u);
	}

	if (lseek(out_fd, (off_t)code_limit, SEEK_SET) < 0 || write_exact(out_fd, sig, sig_len) < 0) {
		free(sig);
		close(out_fd);
		unlink(out_tmp);
		set_err(errbuf, errsz, "failed writing code signature blob");
		return -1;
	}
	free(sig);
	fchmod(out_fd, orig_mode & 07777);
	close(out_fd);

	if (rename(out_tmp, path) < 0) {
		unlink(out_tmp);
		set_err(errbuf, errsz, "rename failed: %s", strerror(errno));
		return -1;
	}
	return 0;
}
