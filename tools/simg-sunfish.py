#!/usr/bin/env python3
"""Android sparse image (.simg) generator from HFS+/HFSX allocation bitmap.

Emits ZERO FILL chunks:
  - Every allocated 4 KiB block (plus volume & alternate headers) -> RAW
  - Every free block run and leading --offset -> DONT_CARE

Why:
  1) `img2simg -s` skips zero-filled pages inside allocated files, leaving stale
     flash blocks behind when overwriting userdata.
  2) Pixel 4a ABL handles giant FILL chunks poorly/slowly; using RAW for
     allocated blocks and DONT_CARE for free blocks keeps flashing fast and
     bit-exact without any FILL chunks.
"""

import argparse
import os
import struct
import sys


MAGIC = 0xED26FF3A
CHUNK_RAW = 0xCAC1
CHUNK_FILL = 0xCAC2
CHUNK_DONT_CARE = 0xCAC3

FILE_HDR_FMT = "<IHHHHIIII"
FILE_HDR_SZ = 28
CHUNK_HDR_FMT = "<HHII"
CHUNK_HDR_SZ = 12
BS = 4096


def parse_size(text):
    units = {"K": 1 << 10, "M": 1 << 20, "G": 1 << 30}
    if text and text[-1].upper() in units:
        return int(text[:-1]) * units[text[-1].upper()]
    return int(text, 0)


def read_allocation(f, img_size):
    """Return (alloc_bytearray, hfs_block_size, total_hfs_blocks, used_hfs_blocks, vol_bytes)."""
    if img_size < 2048:
        sys.exit(f"Image too small ({img_size} bytes)")
    f.seek(1024)
    vh = f.read(512)
    if vh[:2] not in (b"H+", b"HX"):
        sys.exit(f"Not an HFS+/HFSX image (signature {vh[:2]!r})")
    hbs, total = struct.unpack_from(">II", vh, 40)
    vol = hbs * total
    if vol > img_size:
        sys.exit(f"HFS+ volume ({vol} B) exceeds file size ({img_size} B)")
    if hbs == 0 or hbs % 512 != 0 or (BS % hbs != 0 and hbs % BS != 0):
        sys.exit(f"Unsupported HFS+ block size {hbs}")

    _, _, fork_blocks = struct.unpack_from(">QII", vh, 112)
    extents = [struct.unpack_from(">II", vh, 128 + 8 * i) for i in range(8)]
    if sum(cnt for _, cnt in extents) < fork_blocks:
        sys.exit("Allocation file continues in extents overflow file (unsupported)")

    bitmap = bytearray()
    for start, cnt in extents:
        if cnt:
            f.seek(start * hbs)
            bitmap += f.read(cnt * hbs)

    need = (total + 7) // 8
    if len(bitmap) < need:
        sys.exit(f"Allocation bitmap truncated: {len(bitmap)} < {need} bytes")
    bitmap = bitmap[:need]

    nblk = (img_size + BS - 1) // BS
    alloc = bytearray(nblk)
    used = 0

    def mark(first, n):
        a = first * hbs // BS
        b = ((first + n) * hbs + BS - 1) // BS
        b = min(b, nblk)
        if b > a:
            alloc[a:b] = b"\x01" * (b - a)

    run = None
    for i, byte in enumerate(bitmap):
        if byte == 0xFF:
            if run is None:
                run = i * 8
            used += 8
            continue
        if byte == 0 and run is None:
            continue
        for bit in range(8):
            blk = i * 8 + bit
            if blk >= total:
                break
            if byte & (0x80 >> bit):
                used += 1
                if run is None:
                    run = blk
            elif run is not None:
                mark(run, blk - run)
                run = None
    if run is not None:
        mark(run, min(len(bitmap) * 8, total) - run)
    used = min(used, total)

    for byte in (0, 1024, vol - 1024, vol - 512):
        if 0 <= byte // BS < nblk:
            alloc[byte // BS] = 1
    return alloc, hbs, total, used, vol


def iter_runs(alloc):
    n = len(alloc)
    i = 0
    while i < n:
        val = alloc[i]
        j = alloc.find(b"\x00" if val else b"\x01", i)
        if j < 0:
            j = n
        yield i, j - i, val
        i = j


def write_sparse(src_f, out_path, alloc, head_bytes, max_chunk, force):
    if os.path.exists(out_path) and not force:
        sys.exit(f"Refusing to overwrite {out_path} (pass --force)")

    stats = {"raw": 0, "fill": 0, "dc": 0, "raw_b": 0, "dc_b": 0}
    chunks = 0

    with open(out_path, "wb") as out:
        out.write(bytes(FILE_HDR_SZ))

        def emit(kind, blocks, payload=b""):
            nonlocal chunks
            out.write(struct.pack(CHUNK_HDR_FMT, kind, 0, blocks, CHUNK_HDR_SZ + len(payload)))
            if payload:
                out.write(payload)
            chunks += 1
            if kind == CHUNK_RAW:
                stats["raw"] += 1
                stats["raw_b"] += blocks * BS
            elif kind == CHUNK_DONT_CARE:
                stats["dc"] += 1
                stats["dc_b"] += blocks * BS
            elif kind == CHUNK_FILL:
                stats["fill"] += 1

        if head_bytes:
            emit(CHUNK_DONT_CARE, head_bytes // BS)

        for start, count, used in iter_runs(alloc):
            if not used:
                emit(CHUNK_DONT_CARE, count)
                continue
            for s in range(start, start + count, max_chunk):
                n = min(max_chunk, start + count - s)
                src_f.seek(s * BS)
                data = src_f.read(n * BS)
                if len(data) < n * BS:
                    data += bytes(n * BS - len(data))
                emit(CHUNK_RAW, n, data)

        total_blks = head_bytes // BS + len(alloc)
        out.seek(0)
        out.write(
            struct.pack(
                FILE_HDR_FMT,
                MAGIC,
                1,
                0,
                FILE_HDR_SZ,
                CHUNK_HDR_SZ,
                BS,
                total_blks,
                chunks,
                0,
            )
        )
    return chunks, total_blks, stats


def verify_sparse(src_f, simg_path, alloc, head_bytes):
    bad = 0
    covered = 0
    fill_chunks = 0
    with open(simg_path, "rb") as s:
        hdr = s.read(FILE_HDR_SZ)
        magic, major, minor, fhs, chs, bs, total_blks, nchunks, _ = struct.unpack(
            FILE_HDR_FMT, hdr
        )
        if magic != MAGIC or major != 1 or bs != BS:
            sys.exit(f"Invalid sparse image header in {simg_path}")
        s.seek(fhs)
        pos = 0
        for c in range(nchunks):
            kind, _, blocks, tot = struct.unpack(CHUNK_HDR_FMT, s.read(chs)[:CHUNK_HDR_SZ])
            payload = tot - chs
            lo = pos - head_bytes // BS
            hi = pos + blocks - head_bytes // BS
            if kind == CHUNK_DONT_CARE:
                if hi > 0 and alloc.find(b"\x01", max(lo, 0), min(hi, len(alloc))) >= 0:
                    print(f"ERROR chunk {c}: DONT_CARE overlaps allocated blocks {lo}..{hi}")
                    bad += 1
            elif kind == CHUNK_FILL:
                fill_chunks += 1
                print(f"ERROR chunk {c}: unexpected FILL chunk (expected 0 FILL chunks)")
                s.seek(payload, os.SEEK_CUR)
                bad += 1
            elif kind == CHUNK_RAW:
                if lo < 0 or hi > len(alloc):
                    print(f"ERROR chunk {c}: RAW outside image range ({lo}..{hi})")
                    bad += 1
                rem = blocks
                b = lo
                while rem > 0:
                    n = min(rem, 1024)
                    want = s.read(n * BS)
                    src_f.seek(b * BS)
                    got = src_f.read(n * BS)
                    if len(got) < n * BS:
                        got += bytes(n * BS - len(got))
                    if got != want:
                        print(f"ERROR chunk {c}: data mismatch at blocks {b}..{b + n}")
                        bad += 1
                    b += n
                    rem -= n
                covered += alloc[max(lo, 0) : min(hi, len(alloc))].count(1)
            else:
                sys.exit(f"ERROR chunk {c}: unknown chunk type {kind:#x}")
            pos += blocks
        if pos != total_blks:
            print(f"ERROR: block sum {pos} != header total_blks {total_blks}")
            bad += 1

    want_cnt = alloc.count(1)
    if covered != want_cnt:
        print(f"ERROR: covered allocated blocks {covered} != expected {want_cnt}")
        bad += 1

    print(
        f"verify: {nchunks} chunks, {total_blks} blocks, fill={fill_chunks}, "
        f"{covered}/{want_cnt} allocated blocks verified, {bad} problems"
    )
    return bad


def main():
    ap = argparse.ArgumentParser(
        description="Build zero-FILL Android sparse image from HFS+/HFSX image"
    )
    ap.add_argument("image", help="Input raw HFS+/HFSX image")
    ap.add_argument("output", help="Output .simg file")
    ap.add_argument("--offset", default="0", help="Leading DONT_CARE bytes (e.g. 16G)")
    ap.add_argument(
        "--max-chunk",
        type=int,
        default=4096,
        help="Max 4 KiB blocks per RAW chunk (default 4096 = 16 MiB)",
    )
    ap.add_argument("--force", action="store_true", help="Overwrite existing output")
    ap.add_argument("--stats", action="store_true", help="Print detailed chunk statistics")
    ap.add_argument("--verify", action="store_true", help="Verify output against input")
    args = ap.parse_args()

    head_bytes = parse_size(args.offset)
    if head_bytes % BS != 0:
        sys.exit(f"--offset must be a multiple of {BS}")

    with open(args.image, "rb") as f:
        f.seek(0, os.SEEK_END)
        img_size = f.tell()
        alloc, hbs, total, used, vol = read_allocation(f, img_size)
        must_write = alloc.count(1)
        if args.stats or args.verify:
            print(
                f"HFS: block={hbs}, {total} blocks ({vol >> 20} MiB), {used} used, "
                f"{total - used} free; {must_write}/{len(alloc)} 4 KiB blocks to write"
            )
        if not (args.verify and os.path.exists(args.output) and not args.force):
            chunks, blocks, st = write_sparse(
                f, args.output, alloc, head_bytes, args.max_chunk, args.force
            )
            print(
                f"{args.output}: {chunks} chunks, {blocks} blocks "
                f"(RAW={st['raw']} {st['raw_b'] / 2**20:.1f} MiB, "
                f"FILL={st['fill']}, DONT_CARE={st['dc']} {st['dc_b'] / 2**20:.1f} MiB)"
            )
        if args.verify:
            if verify_sparse(f, args.output, alloc, head_bytes):
                sys.exit(1)


if __name__ == "__main__":
    main()
