/*
 * Safe in-place XNU boot-args editor.
 * Preserves any trailing bytes at or past usable_size (ramlog VAs).
 */
#include "cmdline.h"

static int is_space(char c)
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r';
}

static unsigned tok_key_len(const char *tok, unsigned len)
{
	for (unsigned i = 0; i < len; i++) {
		if (tok[i] == '=')
			return i;
	}
	return len;
}

static int key_matches_list(const char *tok, unsigned tok_len, const char *list)
{
	if (!list)
		return 0;
	unsigned klen = tok_key_len(tok, tok_len);
	const char *p = list;
	while (*p) {
		while (*p && is_space(*p))
			p++;
		if (!*p)
			break;
		const char *start = p;
		while (*p && !is_space(*p))
			p++;
		unsigned llen = (unsigned)(p - start);
		unsigned lklen = tok_key_len(start, llen);
		if (lklen == klen) {
			int same = 1;
			for (unsigned i = 0; i < klen; i++) {
				if (tok[i] != start[i]) {
					same = 0;
					break;
				}
			}
			if (same)
				return 1;
		}
	}
	return 0;
}

static int append_token(char *dst, unsigned cap, unsigned *pos, const char *tok, unsigned len)
{
	if (len == 0)
		return 0;
	unsigned need = len + (*pos > 0 ? 1u : 0u);
	if (*pos + need >= cap)
		return -1;
	if (*pos > 0)
		dst[(*pos)++] = ' ';
	for (unsigned i = 0; i < len; i++)
		dst[(*pos)++] = tok[i];
	return 0;
}

int cmdline_apply(char *buf, unsigned usable_size, const char *add_args, const char *del_args)
{
	if (!buf || usable_size == 0)
		return -1;
	if (usable_size > CMDLINE_TOTAL_SIZE)
		usable_size = CMDLINE_TOTAL_SIZE;

	char tmp[CMDLINE_TOTAL_SIZE];
	unsigned out = 0;
	int truncated = 0;

	/* Guarantee NUL termination within usable_size before scanning buf. */
	unsigned in_len = 0;
	while (in_len + 1u < usable_size && buf[in_len] != '\0')
		in_len++;

	unsigned i = 0;
	while (i < in_len) {
		while (i < in_len && is_space(buf[i]))
			i++;
		if (i >= in_len)
			break;
		unsigned start = i;
		while (i < in_len && !is_space(buf[i]))
			i++;
		unsigned len = i - start;
		if (key_matches_list(buf + start, len, del_args) ||
		    key_matches_list(buf + start, len, add_args))
			continue;
		if (append_token(tmp, usable_size, &out, buf + start, len) != 0) {
			truncated = 1;
			break;
		}
	}

	if (add_args) {
		const char *p = add_args;
		while (*p) {
			while (*p && is_space(*p))
				p++;
			if (!*p)
				break;
			const char *start = p;
			while (*p && !is_space(*p))
				p++;
			if (append_token(tmp, usable_size, &out, start, (unsigned)(p - start)) != 0) {
				truncated = 1;
				break;
			}
		}
	}

	for (unsigned k = 0; k < out; k++)
		buf[k] = tmp[k];
	for (unsigned k = out; k < usable_size; k++)
		buf[k] = '\0';

	return truncated ? -1 : 0;
}
