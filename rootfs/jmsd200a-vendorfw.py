#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Copy VDEC firmware & OP-TEE TA read-only from the box's own Android super partition.

Unlike upstream beta3's jmsc200a-vendorfw (which only reads LP metadata slot 0),
this scans all metadata slots (preferring slot 1 / vendor_b on A/B JMSD200A units,
falling back to vendor_a). Nothing on eMMC is written.
"""
import argparse
import hashlib
import os
import struct
import subprocess
import sys
import tempfile

TA_UUID = "526fc4fc-7ee6-4a12-96e3-83da9565bce8"
FILES = [
    ("lib/firmware/video/video_ucode.bin", "lib/firmware/video_ucode.bin", 4096),
    (f"lib/teetz/{TA_UUID}.ta", f"lib/optee_armtz/{TA_UUID}.ta", 1024),
]
GEOMETRY_MAGIC = 0x616C4467
HEADER_MAGIC = 0x414C5030
LP_RESERVED = 4096
TARGET_LINEAR = 0


def log(msg: str) -> None:
    print(f"vendorfw: {msg}", flush=True)


def run(*cmd: str, check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, check=check, capture_output=True, text=True)


def lp_candidates(dev: str):
    """Return [(slot, name, [(start_byte, size_byte), ...]), ...] across all slots."""
    cands = []
    with open(dev, "rb") as f:
        f.seek(LP_RESERVED)
        g = f.read(4096)
        magic, _, _, meta_max, slots, _ = struct.unpack_from("<II32sIII", g, 0)
        if magic != GEOMETRY_MAGIC:
            raise SystemExit(f"not an Android super partition (geometry magic {magic:08x})")
        slot_order = [s for s in (1, 0, 2) if s < slots] + [s for s in range(slots) if s > 2]
        for s in slot_order:
            off = LP_RESERVED + 2 * 4096 + s * meta_max
            f.seek(off)
            h = f.read(256)
            hmagic, _, _, hsize = struct.unpack_from("<IHHI", h, 0)
            if hmagic != HEADER_MAGIC:
                continue
            tables_size, = struct.unpack_from("<I", h, 44)
            p_off, p_n, p_sz, e_off, e_n, e_sz = struct.unpack_from("<6I", h, 80)
            f.seek(off + hsize)
            t = f.read(tables_size)
            ext = [struct.unpack_from("<QIQI", t, e_off + i * e_sz) for i in range(e_n)]
            for i in range(p_n):
                name, _, first, num, _ = struct.unpack_from("<36sIIII", t, p_off + i * p_sz)
                name = name.rstrip(b"\0").decode()
                if name not in ("vendor_b", "vendor_a", "vendor") or num == 0:
                    continue
                segs = []
                for nsec, ttype, data, _ in ext[first:first + num]:
                    if ttype != TARGET_LINEAR:
                        segs = None
                        break
                    segs.append((data * 512, nsec * 512))
                if segs:
                    cands.append((s, name, segs))
    cands.sort(key=lambda x: (0 if x[1] == "vendor_b" else (1 if x[1] == "vendor_a" else 2), x[0]))
    return cands


def map_readonly(dev: str, name: str, segs) -> str:
    table, pos = [], 0
    for start, size in segs:
        table.append(f"{pos // 512} {size // 512} linear {dev} {start // 512}")
        pos += size
    run("dmsetup", "create", "--readonly", name, "--table", "\n".join(table))
    run("dmsetup", "mknodes", name, check=False)
    return f"/dev/mapper/{name}"


def main() -> int:
    ap = argparse.ArgumentParser(description="Extract VDEC firmware RO from Android super partition")
    ap.add_argument("--super", default="/dev/super")
    ap.add_argument("--root", default="/")
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()

    cands = lp_candidates(a.super)
    if not cands:
        raise SystemExit("no vendor partition found in any LP metadata slot")
    log("candidates: " + ", ".join(f"slot{s}:{n}({len(segs)} ext)" for s, n, segs in cands))

    run("modprobe", "dm_mod", check=False)
    for s, name, segs in cands:
        dm = f"jmsd-vfw-s{s}-{name}"
        mnt = tempfile.mkdtemp(prefix="vendorfw-")
        mapped = False
        try:
            path = map_readonly(a.super, dm, segs)
            mapped = True
            r = run("mount", "-t", "ext4", "-o", "ro,noload", path, mnt, check=False)
            if r.returncode != 0:
                log(f"slot{s}:{name}: mount failed: {r.stderr.strip()}")
                continue
            try:
                found = []
                for src, dst, min_sz in FILES:
                    p = os.path.join(mnt, src)
                    if not os.path.isfile(p):
                        log(f"slot{s}:{name}: missing /{src}")
                        break
                    data = open(p, "rb").read()
                    if len(data) < min_sz:
                        log(f"slot{s}:{name}: /{src} too small ({len(data)} < {min_sz})")
                        break
                    found.append((src, dst, data))
                if len(found) != len(FILES):
                    continue
                for src, dst, data in found:
                    out = os.path.join(a.root, dst)
                    digest = hashlib.sha256(data).hexdigest()[:16]
                    log(f"slot{s}:{name}:/{src} -> {out} ({len(data)} B, sha256={digest})")
                    if not a.dry_run:
                        os.makedirs(os.path.dirname(out), exist_ok=True)
                        tmp = out + ".new"
                        with open(tmp, "wb") as f:
                            f.write(data)
                        os.chmod(tmp, 0o644)
                        os.replace(tmp, out)
                return 0
            finally:
                run("umount", mnt, check=False)
        finally:
            if mapped:
                run("dmsetup", "remove", dm, check=False)
            os.rmdir(mnt)
    raise SystemExit("video decoder files not found in any vendor partition")


if __name__ == "__main__":
    sys.exit(main())
