#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Build a self-contained, non-proprietary release installer zip for JMSD200A.

Produces out/jmsd200a-linux-<VERSION>.zip (+ .sha256) with complete internal
SHA256SUMS, structured like upstream jmsc200a-linux-*.zip.

Refuses to package proprietary OEM firmware (rtl8822*, rtw8822*, video_ucode*,
*.ta) or personalized disk images (jmsd-root-*.img).

Usage:
  python3 scripts/08_build_release_zip.py [--prebuilt ./prebuilt] [--out ./out] [--lite]
"""
import argparse
import hashlib
import os
import pathlib
import re
import zipfile

FORBIDDEN_RE = re.compile(
    r"(rtl8822|rtw8822|video_ucode|\.ta$|jmsd-root-.*\.img$)",
    re.IGNORECASE,
)

PAYLOAD_FULL = (
    "main-rootfs.tar.gz",
    "modules-7.3.9-jmsc200a-b3.tar.gz",
    "ao-cec-g12a-sc2.ko",
    "tee-supplicant",
    "optee-client-LICENSE",
    "jmsc200a-libva-v4l2-request_1.2-1jmsc1_arm64.deb",
)
PAYLOAD_LITE = (
    "ao-cec-g12a-sc2.ko",
    "tee-supplicant",
    "optee-client-LICENSE",
    "jmsc200a-libva-v4l2-request_1.2-1jmsc1_arm64.deb",
)
BOOT_IMAGES = (
    "boot-ml-usb-b3.img",
    "jmsd200a-b3-hs200.dtb",
)


def sha256_file(p: pathlib.Path) -> str:
    h = hashlib.sha256()
    with p.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_sums(p: pathlib.Path) -> dict:
    out = {}
    if p.is_file():
        for line in p.read_text().splitlines():
            parts = line.strip().split()
            if len(parts) >= 2:
                out[parts[1].lstrip("*")] = parts[0]
    return out


def collect_dir(repo: pathlib.Path, rel: str):
    base = repo / rel
    if not base.exists():
        return []
    skip_suffixes = {".pyc", ".o", ".ko", ".cmd", ".mod", ".order", ".symvers"}
    items = []
    for p in sorted(base.rglob("*")):
        if not p.is_file() or "__pycache__" in p.parts:
            continue
        if p.suffix in skip_suffixes or p.name.endswith(".mod.c") or p.name.startswith("."):
            continue
        items.append((p, p.relative_to(repo).as_posix()))
    return items


def main() -> None:
    ap = argparse.ArgumentParser(description="Build jmsd200a-linux release installer zip")
    ap.add_argument("--prebuilt", type=pathlib.Path, default=None)
    ap.add_argument("--debs-dir", type=pathlib.Path, default=None, help="Directory of extra redistributable .debs (default: ./out/debs)")
    ap.add_argument("--no-extra-debs", action="store_true", help="Do not bundle extra .debs from --debs-dir")
    ap.add_argument("--out", type=pathlib.Path, default=None)
    ap.add_argument("--version", default=None)
    ap.add_argument("--lite", action="store_true", help="Exclude rootfs/modules tarballs (small boot+tools zip)")
    args = ap.parse_args()

    repo = pathlib.Path(__file__).resolve().parent.parent
    prebuilt = args.prebuilt or (repo / "prebuilt")
    debs_dir = args.debs_dir or (repo / "out" / "debs")
    out_dir = args.out or (repo / "out")
    ver = args.version or (repo / "VERSION").read_text().strip()
    suffix = "-lite" if args.lite else ""
    prefix = f"jmsd200a-linux-{ver}{suffix}"
    zip_path = out_dir / f"{prefix}.zip"

    sums_ref = parse_sums(prebuilt / "SHA256SUMS")

    # Gather (src_path, archive_rel_path)
    entries = []
    for top in ("VERSION", "LICENSE", "README.md", "install.sh"):
        p = repo / top
        if p.is_file():
            dst = "LICENSE.txt" if top == "LICENSE" else top
            entries.append((p, dst))

    for d in ("box", "build", "dts", "patches", "rootfs", "scripts", "tools", "docs"):
        entries.extend(collect_dir(repo, d))

    # Add prebuilt binaries (verified against prebuilt/SHA256SUMS)
    env_tool = prebuilt / "jmsc200a-env"
    if not env_tool.is_file():
        raise SystemExit(f"Missing {env_tool}")
    entries.append((env_tool, "box/jmsc200a-env"))

    for name in BOOT_IMAGES:
        p = prebuilt / name
        if not p.is_file():
            raise SystemExit(f"Missing {p}")
        entries.append((p, f"images/{name}"))

    payload_list = PAYLOAD_LITE if args.lite else PAYLOAD_FULL
    for name in payload_list:
        p = prebuilt / name
        if not p.is_file():
            raise SystemExit(f"Missing {p}")
        entries.append((p, f"payload/{name}"))

    # Optionally bundle built free .debs (exclude pipewire-bt-aac which depends on non-free libfdk-aac)
    if not args.no_extra_debs and debs_dir.is_dir():
        for p in sorted(debs_dir.glob("*.deb")):
            if p.name.startswith("jmsc200a-pipewire-bt-aac_"):
                print(f"SKIP non-free-dep deb from release zip: {p.name}")
                continue
            entries.append((p, f"payload/debs/{p.name}"))

    # Safety & integrity checks
    seen = set()
    sum_lines = []
    for src, arc in entries:
        if FORBIDDEN_RE.search(src.name) or FORBIDDEN_RE.search(arc):
            raise SystemExit(f"ABORT: refused proprietary/personal file: {arc}")
        if arc in seen:
            raise SystemExit(f"ABORT: duplicate archive path: {arc}")
        seen.add(arc)
        digest = sha256_file(src)
        if src.parent == prebuilt and src.name in sums_ref:
            if digest != sums_ref[src.name]:
                raise SystemExit(f"ABORT: SHA-256 mismatch for {src}: got {digest}, want {sums_ref[src.name]}")
        sum_lines.append(f"{digest}  {arc}")

    out_dir.mkdir(parents=True, exist_ok=True)
    tmp_zip = zip_path.with_suffix(".zip.tmp")
    with zipfile.ZipFile(tmp_zip, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as zf:
        for src, arc in sorted(entries, key=lambda x: x[1]):
            st = src.stat()
            zi = zipfile.ZipInfo(f"{prefix}/{arc}", date_time=(2026, 12, 27, 0, 0, 0))
            zi.external_attr = (st.st_mode & 0o7777) << 16
            # Avoid double-compressing already compressed tar/deb/gz files
            zi.compress_type = zipfile.ZIP_STORED if src.suffix in (".gz", ".xz", ".deb") else zipfile.ZIP_DEFLATED
            with src.open("rb") as f:
                zf.writestr(zi, f.read())
        sums_bytes = ("\n".join(sorted(sum_lines, key=lambda s: s.split()[1])) + "\n").encode("utf-8")
        zi = zipfile.ZipInfo(f"{prefix}/SHA256SUMS", date_time=(2026, 12, 27, 0, 0, 0))
        zi.external_attr = 0o644 << 16
        zf.writestr(zi, sums_bytes)

    os.replace(tmp_zip, zip_path)
    zsha = sha256_file(zip_path)
    sha_file = zip_path.with_suffix(".zip.sha256")
    sha_file.write_text(f"{zsha}  {zip_path.name}\n")
    print(f"BUILT: {zip_path} ({zip_path.stat().st_size / (1024*1024):.1f} MiB, {len(entries)+1} files)")
    print(f"SHA256: {zsha}")


if __name__ == "__main__":
    main()
