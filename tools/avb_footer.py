#!/usr/bin/env python3
"""Pure-Python AVB 2.0 unsigned hash footer generator and verifier.

Implements `add_hash_footer` and `verify` compatible with Qualcomm ABL on
Google Pixel 4a (sunfish), matching AOSP avbtool for unsigned (algorithm NONE)
boot images padded to partition_size (64 MiB).
"""

import argparse
import hashlib
import os
import struct
import sys


AVB_MAGIC = b"AVB0"
AVB_FOOTER_MAGIC = b"AVBf"
AVB_VBMETA_HEADER_SIZE = 256
AVB_FOOTER_SIZE = 64
AVB_ALIGNMENT = 4096
AVB_BLOCK_ALIGN = 64

AVB_DESC_TAG_PROPERTY = 0
AVB_DESC_TAG_HASH = 2
AVB_HASH_DESC_FIXED = 116  # excludes 16-byte AvbDescriptor header


def round_up(n, align):
    return (n + align - 1) // align * align


def encode_property_descriptor(key, val):
    kb = key.encode("utf-8")
    vb = val.encode("utf-8")
    raw = struct.pack(">QQ", len(kb), len(vb)) + kb + b"\x00" + vb + b"\x00"
    padded_len = round_up(len(raw), 8)
    raw = raw.ljust(padded_len, b"\x00")
    return struct.pack(">QQ", AVB_DESC_TAG_PROPERTY, padded_len) + raw


def encode_hash_descriptor(partition_name, image_size, digest, salt=b"", flags=0):
    part_b = partition_name.encode("utf-8")
    alg_b = b"sha256".ljust(32, b"\x00")
    body = (
        struct.pack(
            ">Q32sIIII60s",
            image_size,
            alg_b,
            len(part_b),
            len(salt),
            len(digest),
            flags,
            b"\x00" * 60,
        )
        + part_b
        + salt
        + digest
    )
    padded_len = round_up(len(body), 8)
    body = body.ljust(padded_len, b"\x00")
    return struct.pack(">QQ", AVB_DESC_TAG_HASH, padded_len) + body


def build_vbmeta(descriptors):
    aux_data = b"".join(descriptors)
    aux_padded = round_up(len(aux_data), AVB_BLOCK_ALIGN)
    aux_block = aux_data.ljust(aux_padded, b"\x00")
    release = b"avb_footer.py 1.0".ljust(48, b"\x00")
    hdr = struct.pack(
        ">4sIIQQI11QII48s80s",
        AVB_MAGIC,
        1,  # required_libavb_version_major
        0,  # required_libavb_version_minor
        0,  # authentication_data_block_size (algorithm NONE)
        aux_padded,
        0,  # algorithm_type = NONE
        0,
        0,  # hash_offset, hash_size
        0,
        0,  # signature_offset, signature_size
        0,
        0,  # public_key_offset, public_key_size
        0,
        0,  # public_key_metadata_offset, public_key_metadata_size
        0,  # descriptors_offset
        len(aux_data),
        0,  # rollback_index
        0,  # flags
        0,  # rollback_index_location
        release,
        b"\x00" * 80,
    )
    assert len(hdr) == AVB_VBMETA_HEADER_SIZE
    return hdr + aux_block


def cmd_add_hash_footer(args):
    if args.algorithm not in ("NONE", "SHA256"):
        sys.exit(f"Unsupported algorithm {args.algorithm!r} (only NONE/SHA256 supported)")
    salt = bytes.fromhex(args.salt) if args.salt else b""
    with open(args.image, "rb") as f:
        orig_data = f.read()
    orig_size = len(orig_data)

    h = hashlib.sha256()
    if salt:
        h.update(salt)
    h.update(orig_data)
    digest = h.digest()

    descs = [encode_hash_descriptor(args.partition_name, orig_size, digest, salt=salt)]
    for prop in args.prop or []:
        if ":" not in prop:
            sys.exit(f"Invalid --prop {prop!r}, expected key:value")
        k, v = prop.split(":", 1)
        descs.append(encode_property_descriptor(k, v))

    vbmeta = build_vbmeta(descs)
    vbmeta_offset = round_up(orig_size, AVB_ALIGNMENT)
    needed = vbmeta_offset + round_up(len(vbmeta), AVB_ALIGNMENT) + AVB_ALIGNMENT
    if args.partition_size < needed:
        sys.exit(
            f"partition_size ({args.partition_size}) too small for image + vbmeta ({needed})"
        )

    footer = struct.pack(
        ">4sIIQQQ28s",
        AVB_FOOTER_MAGIC,
        1,
        0,
        orig_size,
        vbmeta_offset,
        len(vbmeta),
        b"\x00" * 28,
    )
    assert len(footer) == AVB_FOOTER_SIZE

    with open(args.image, "r+b") as f:
        f.seek(orig_size)
        if vbmeta_offset > orig_size:
            f.write(b"\x00" * (vbmeta_offset - orig_size))
        f.write(vbmeta)
        pad_tail = (args.partition_size - AVB_FOOTER_SIZE) - (vbmeta_offset + len(vbmeta))
        if pad_tail > 0:
            chunk = b"\x00" * 65536
            while pad_tail >= len(chunk):
                f.write(chunk)
                pad_tail -= len(chunk)
            if pad_tail:
                f.write(b"\x00" * pad_tail)
        f.write(footer)

    print(
        f"avb_footer: added NONE+SHA256 footer ({args.partition_name}, "
        f"orig={orig_size}, vbmeta@{vbmeta_offset}+{len(vbmeta)}, total={args.partition_size})"
    )


def cmd_verify(args):
    with open(args.image, "rb") as f:
        f.seek(0, os.SEEK_END)
        total = f.tell()
        if total < AVB_FOOTER_SIZE + AVB_VBMETA_HEADER_SIZE:
            sys.exit("Image too small to contain AVB footer")
        f.seek(total - AVB_FOOTER_SIZE)
        footer_raw = f.read(AVB_FOOTER_SIZE)
        magic, maj, min_v, orig_size, vb_off, vb_len, _ = struct.unpack(
            ">4sIIQQQ28s", footer_raw
        )
        if magic != AVB_FOOTER_MAGIC:
            sys.exit(f"Bad AVB footer magic: {magic!r}")
        if vb_off < orig_size or vb_off + vb_len > total - AVB_FOOTER_SIZE:
            sys.exit(f"Invalid footer offsets: orig={orig_size} vb={vb_off}+{vb_len}")

        f.seek(vb_off)
        vb_raw = f.read(vb_len)
        vb_magic, vmaj, vmin, auth_sz, aux_sz, alg, *rest = struct.unpack(
            ">4sIIQQI11QII48s80s", vb_raw[:AVB_VBMETA_HEADER_SIZE]
        )
        if vb_magic != AVB_MAGIC:
            sys.exit(f"Bad VBMeta magic: {vb_magic!r}")
        desc_off = rest[8]
        desc_sz = rest[9]
        aux_start = AVB_VBMETA_HEADER_SIZE + auth_sz
        desc_blob = vb_raw[aux_start + desc_off : aux_start + desc_off + desc_sz]

        pos = 0
        found_hash = False
        while pos + 16 <= len(desc_blob):
            tag, nbytes = struct.unpack_from(">QQ", desc_blob, pos)
            body = desc_blob[pos + 16 : pos + 16 + nbytes]
            pos += 16 + nbytes
            if tag == AVB_DESC_TAG_HASH:
                (
                    d_img_sz,
                    d_alg,
                    d_pname_len,
                    d_salt_len,
                    d_dig_len,
                    d_flags,
                    _,
                ) = struct.unpack_from(">Q32sIIII60s", body, 0)
                alg_name = d_alg.split(b"\x00", 1)[0].decode("ascii")
                off = AVB_HASH_DESC_FIXED
                pname = body[off : off + d_pname_len].decode("utf-8")
                off += d_pname_len
                salt = body[off : off + d_salt_len]
                off += d_salt_len
                digest = body[off : off + d_dig_len]
                if d_img_sz != orig_size:
                    sys.exit(f"Size mismatch: footer={orig_size} desc={d_img_sz}")
                if alg_name != "sha256":
                    sys.exit(f"Unsupported hash algorithm in descriptor: {alg_name}")
                f.seek(0)
                h = hashlib.sha256()
                if salt:
                    h.update(salt)
                rem = orig_size
                while rem > 0:
                    chunk = f.read(min(rem, 1024 * 1024))
                    if not chunk:
                        sys.exit("Unexpected EOF reading original image")
                    h.update(chunk)
                    rem -= len(chunk)
                actual = h.digest()
                if actual != digest:
                    sys.exit(
                        f"SHA-256 mismatch for {pname}: got {actual.hex()} expected {digest.hex()}"
                    )
                found_hash = True
                print(
                    f"AVB OK: v{maj}.{min_v} vbmeta v{vmaj}.{vmin} alg={alg} "
                    f"part={pname} orig={orig_size} total={total} sha256={actual.hex()[:16]}..."
                )
        if not found_hash:
            sys.exit("No AvbHashDescriptor found in VBMeta")


def main():
    ap = argparse.ArgumentParser(description="AVB 2.0 unsigned hash footer tool")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_add = sub.add_parser("add_hash_footer")
    p_add.add_argument("--image", required=True)
    p_add.add_argument("--partition_size", type=int, required=True)
    p_add.add_argument("--partition_name", required=True)
    p_add.add_argument("--algorithm", default="NONE")
    p_add.add_argument("--salt", default="")
    p_add.add_argument("--prop", action="append")

    p_ver = sub.add_parser("verify")
    p_ver.add_argument("--image", required=True)

    args = ap.parse_args()
    if args.cmd == "add_hash_footer":
        cmd_add_hash_footer(args)
    elif args.cmd == "verify":
        cmd_verify(args)


if __name__ == "__main__":
    main()
