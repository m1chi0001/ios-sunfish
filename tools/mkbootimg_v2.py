#!/usr/bin/env python3
"""Pure-Python Android boot.img (header version 0-2) builder.

Drop-in replacement for AOSP mkbootimg for Pixel 4a (sunfish) shim images.
Produces headers compatible with Qualcomm ABL and tools/unpack_bootv2.py.
"""

import argparse
import hashlib
import os
import re
import struct
import sys


BOOT_MAGIC = b"ANDROID!"
BOOT_NAME_SIZE = 16
BOOT_ARGS_SIZE = 512
BOOT_EXTRA_ARGS_SIZE = 1024
BOOT_ID_SIZE = 32
BOOT_HEADER_V2_SIZE = 1660


def parse_int(val):
    return int(val, 0)


def pack_os_version(version_str, patch_str):
    ver_bits = 0
    patch_bits = 0
    if version_str:
        parts = [int(x) for x in version_str.split(".")]
        while len(parts) < 3:
            parts.append(0)
        a, b, c = parts[0], parts[1], parts[2]
        if not (0 <= a < 128 and 0 <= b < 128 and 0 <= c < 128):
            sys.exit(f"Invalid os_version: {version_str}")
        ver_bits = (a << 14) | (b << 7) | c
    if patch_str:
        m = re.fullmatch(r"(\d{4})-(\d{2})(?:-\d{2})?", patch_str)
        if not m:
            sys.exit(f"Invalid os_patch_level: {patch_str}")
        year, month = int(m.group(1)), int(m.group(2))
        if year < 2000 or not (1 <= month <= 12):
            sys.exit(f"Out-of-range os_patch_level: {patch_str}")
        patch_bits = ((year - 2000) << 4) | month
    return (ver_bits << 11) | patch_bits


def pad_bytes(data, page_size):
    rem = len(data) % page_size
    if rem:
        return data + b"\x00" * (page_size - rem)
    return data


def read_opt(path):
    if not path:
        return b""
    with open(path, "rb") as f:
        return f.read()


def main():
    ap = argparse.ArgumentParser(description="Build an Android boot.img v0/v1/v2")
    ap.add_argument("--header_version", type=int, default=2, choices=(0, 1, 2))
    ap.add_argument("--kernel", required=True)
    ap.add_argument("--ramdisk", default=None)
    ap.add_argument("--second", default=None)
    ap.add_argument("--recovery_dtbo", default=None)
    ap.add_argument("--dtb", default=None)
    ap.add_argument("--base", type=parse_int, default=0)
    ap.add_argument("--kernel_offset", type=parse_int, default=0x8000)
    ap.add_argument("--ramdisk_offset", type=parse_int, default=0x1000000)
    ap.add_argument("--second_offset", type=parse_int, default=0xF00000)
    ap.add_argument("--tags_offset", type=parse_int, default=0x100)
    ap.add_argument("--dtb_offset", type=parse_int, default=0x1F00000)
    ap.add_argument("--pagesize", type=parse_int, default=4096)
    ap.add_argument("--os_version", default="")
    ap.add_argument("--os_patch_level", default="")
    ap.add_argument("--board", default="")
    ap.add_argument("--cmdline", default="")
    ap.add_argument("-o", "--output", required=True)
    args = ap.parse_args()

    ps = args.pagesize
    if ps < 2048 or (ps & (ps - 1)) != 0:
        sys.exit(f"Invalid page size: {ps}")

    kernel = read_opt(args.kernel)
    ramdisk = read_opt(args.ramdisk)
    second = read_opt(args.second)
    rec_dtbo = read_opt(args.recovery_dtbo)
    dtb = read_opt(args.dtb)

    kernel_addr = (args.base + args.kernel_offset) & 0xFFFFFFFF
    ramdisk_addr = (args.base + args.ramdisk_offset) & 0xFFFFFFFF
    second_addr = (args.base + args.second_offset) & 0xFFFFFFFF
    tags_addr = (args.base + args.tags_offset) & 0xFFFFFFFF
    dtb_addr = (args.base + args.dtb_offset) & 0xFFFFFFFFFFFFFFFF
    os_ver = pack_os_version(args.os_version, args.os_patch_level)

    board_b = args.board.encode("utf-8")
    if len(board_b) >= BOOT_NAME_SIZE:
        sys.exit("Board name too long (max 15 bytes)")
    board_b = board_b.ljust(BOOT_NAME_SIZE, b"\x00")

    cmd_b = args.cmdline.encode("utf-8")
    if len(cmd_b) >= BOOT_ARGS_SIZE + BOOT_EXTRA_ARGS_SIZE:
        sys.exit("Command line too long (max 1535 bytes)")
    cmdline_main = cmd_b[: BOOT_ARGS_SIZE - 1].ljust(BOOT_ARGS_SIZE, b"\x00")
    cmdline_extra = cmd_b[BOOT_ARGS_SIZE - 1 :].ljust(BOOT_EXTRA_ARGS_SIZE, b"\x00")

    sha = hashlib.sha1()
    sha.update(kernel)
    sha.update(struct.pack("<I", len(kernel)))
    sha.update(ramdisk)
    sha.update(struct.pack("<I", len(ramdisk)))
    sha.update(second)
    sha.update(struct.pack("<I", len(second)))
    if args.header_version >= 1:
        sha.update(rec_dtbo)
        sha.update(struct.pack("<I", len(rec_dtbo)))
    if args.header_version >= 2:
        sha.update(dtb)
        sha.update(struct.pack("<I", len(dtb)))
    img_id = sha.digest().ljust(BOOT_ID_SIZE, b"\x00")

    def num_pages(size):
        return (size + ps - 1) // ps

    rec_dtbo_offset = 0
    if rec_dtbo:
        rec_dtbo_offset = (
            1 + num_pages(len(kernel)) + num_pages(len(ramdisk)) + num_pages(len(second))
        ) * ps

    hdr_size = 1632
    if args.header_version == 1:
        hdr_size = 1648
    elif args.header_version >= 2:
        hdr_size = BOOT_HEADER_V2_SIZE

    hdr = bytearray(ps)
    hdr[0:8] = BOOT_MAGIC
    struct.pack_into(
        "<10I",
        hdr,
        8,
        len(kernel),
        kernel_addr,
        len(ramdisk),
        ramdisk_addr,
        len(second),
        second_addr,
        tags_addr,
        ps,
        args.header_version,
        os_ver,
    )
    hdr[48:64] = board_b
    hdr[64:576] = cmdline_main
    hdr[576:608] = img_id
    hdr[608:1632] = cmdline_extra
    if args.header_version >= 1:
        struct.pack_into("<IQI", hdr, 1632, len(rec_dtbo), rec_dtbo_offset, hdr_size)
    if args.header_version >= 2:
        struct.pack_into("<IQ", hdr, 1648, len(dtb), dtb_addr)

    out_dir = os.path.dirname(os.path.abspath(args.output))
    if out_dir:
        os.makedirs(out_dir, exist_ok=True)
    with open(args.output, "wb") as f:
        f.write(hdr)
        for part in (kernel, ramdisk, second, rec_dtbo, dtb):
            if part:
                f.write(pad_bytes(part, ps))


if __name__ == "__main__":
    main()
