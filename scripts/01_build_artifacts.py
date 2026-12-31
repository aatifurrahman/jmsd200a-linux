#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Build JMSD200A beta3 USB dual-boot artifacts from upstream inputs.

Inputs (not redistributed in this repo):
  - linux-amlogic-sc2-images/jmsc200a-linux-0.1.0-beta3.zip + build/mkbootv2.py
  - linux-amlogic-sc2 (branch jmsd200a-v7.3.9-b3 @ 05ddaf5d2+, HS200 only)

Outputs in --out (default ./out):
  - boot-ml-usb-b3.img              (repacked ANDROID! v2 + 4 USB host modules)
  - jmsd200a-b3-hs200.dtb           (compiled DTS with 16 KiB tail pad, HS200)
  - main-rootfs.tar.gz              (upstream Debian 13 trixie arm64 rootfs)
  - modules-7.3.9-jmsc200a-b3.tar.gz
  - tee-supplicant                  (upstream RPMB_EMU=OFF optee_client 4.5.0)
  - optee-client-LICENSE
  - jmsc200a-env                    (upstream CRC32-verified env tool)
  - SHA256SUMS
"""
import argparse
import gzip
import hashlib
import os
import pathlib
import re
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import zipfile

USB_MODULES = (
    "phy-meson-g12a-usb2.ko",
    "phy-meson-g12a-usb3-pcie.ko",
    "dwc3.ko",
    "dwc3-meson-g12a.ko",
    "uas.ko",
)

INIT_SCRIPT = r"""#!/bin/busybox sh
B=/bin/busybox
$B mkdir -p /proc /sys /dev /mnt /newroot /tmp /run /bin /sbin /usr/bin /usr/sbin
$B mount -t proc proc /proc
$B mount -t sysfs sysfs /sys
$B mount -t devtmpfs devtmpfs /dev
$B mkdir -p /dev/pts
$B mount -t devpts devpts /dev/pts
$B mount -t tmpfs tmpfs /tmp
$B --install -s
export PATH=/bin:/sbin:/usr/bin:/usr/sbin

k() { echo "initrd-usb: $*" > /dev/kmsg; }
crumb() {
  [ -b /dev/jmsc200a-boot ] && printf 'INITRD-USB %s up=%s %80s\n' "$*" "$(cut -d' ' -f1 /proc/uptime)" " " | \
    dd of=/dev/jmsc200a-boot bs=512 seek=122880 conv=fsync 2>/dev/null
}
dump_dmesg() {
  [ -b /dev/jmsc200a-boot ] || return
  { echo "DMESG-ML $(uname -r) up=$(cut -d' ' -f1 /proc/uptime) tag=$1"; dmesg; } | head -c 1048000 > /tmp/dm
  dd if=/dev/zero bs=1024 count=1024 2>/dev/null | dd of=/dev/jmsc200a-boot bs=1M seek=56 conv=fsync 2>/dev/null
  dd if=/tmp/dm of=/dev/jmsc200a-boot bs=1M seek=56 conv=notrunc,fsync 2>/dev/null
}
link_parts() {
  for u in /sys/class/block/*/uevent; do
    n=$(sed -n 's/^PARTNAME=//p' "$u"); d=$(sed -n 's/^DEVNAME=//p' "$u")
    [ -n "$n" ] && [ -n "$d" ] && [ ! -e "/dev/$n" ] && ln -s "/dev/$d" "/dev/$n"
  done
}
boot_target() {
  set -f; target=; parts=
  for arg in $(cat /proc/cmdline); do
    case "$arg" in
      jboot=*) [ -z "$target" ] || return 1; target=$arg ;;
      blkdevparts=*) [ -z "$parts" ] || return 1; parts=$arg ;;
    esac
  done
  set +f
  case "$target" in
    jboot=boot_a) active=boot_b ;;
    jboot=boot_b) active=boot_a ;;
    *) return 1 ;;
  esac
  target=${target#jboot=}
  case "$parts," in *"($active)ro,"*) ;; *) return 1 ;; esac
  case "$parts," in *"($target),"*) ;; *) return 1 ;; esac
  echo "$target"
}

k "start $(uname -r)"
BOOT=$(boot_target) || { k "invalid boot slot"; reboot -f; exit 1; }
n=0; while [ ! -b "/dev/$BOOT" ] && [ $n -lt 120 ]; do link_parts; [ -b "/dev/$BOOT" ] || sleep 0.25; n=$((n+1)); done
[ -b "/dev/$BOOT" ] && ln -s "/dev/$BOOT" /dev/jmsc200a-boot
crumb "start"

mfail=""
for m in $(cat /lib/modules/modules.order); do
  insmod /lib/modules/$m 2>/tmp/insmod.err || { k "insmod $m FAIL $(cat /tmp/insmod.err)"; mfail="$mfail $m"; }
done
k "usb modules done, failed:$mfail"
crumb "usbmods fails:$mfail"

TARGET_UUID=$(tr " " "\n" < /proc/cmdline | sed -n "s/^jroot_uuid=//p" | head -n 1)
ROOT_DEV=""
n=0
while [ $n -lt 80 ]; do
  DEV=""
  [ -n "$TARGET_UUID" ] && DEV=$(findfs "UUID=$TARGET_UUID" 2>/dev/null || true)
  [ -z "$DEV" ] && DEV=$(findfs "LABEL=jmsd-root" 2>/dev/null || true)
  if [ -n "$DEV" ] && [ -b "$DEV" ]; then
    ROOT_DEV="$DEV"
    break
  fi
  sleep 0.25
  n=$((n+1))
done

if [ -n "$ROOT_DEV" ]; then
  k "found USB root: $ROOT_DEV"
  crumb "found $ROOT_DEV"
  if mount -t ext4 -o rw,noatime "$ROOT_DEV" /newroot; then
    if [ -x /newroot/sbin/init ]; then
      k "switching to USB Debian root ($ROOT_DEV)"
      crumb "switch_root $ROOT_DEV"
      dump_dmesg switch-usb
      mount --move /dev /newroot/dev
      mount --move /sys /newroot/sys
      mount --move /proc /newroot/proc
      exec switch_root /newroot /sbin/init
    fi
    k "no /sbin/init on $ROOT_DEV"
    umount /newroot
  else
    k "mount failed for $ROOT_DEV"
  fi
fi

k "USB root not ready; opening debug telnet"
crumb "usb-fallback"
dump_dmesg usb-fallback
IF=""
n=0; while [ -z "$IF" ] && [ $n -lt 40 ]; do
  for i in eth0 end0; do [ -d /sys/class/net/$i ] && IF=$i; done
  [ -n "$IF" ] || sleep 0.25; n=$((n+1))
done
ip link set lo up
ip addr add 127.0.0.1/8 dev lo
if [ -n "$IF" ]; then
  ip link set $IF up
  ip addr add 169.254.10.2/16 dev $IF 2>/dev/null
fi
telnetd -l /bin/sh -p 23 && k "fallback telnetd on :23 (169.254.10.2)"
t=0
while [ $t -lt 900 ] && [ ! -e /tmp/end ]; do sleep 5; t=$((t+5)); done
reboot -f
"""


def sha256_file(path: pathlib.Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_sums(text: str) -> dict:
    sums = {}
    for line in text.splitlines():
        parts = line.strip().split()
        if len(parts) >= 2:
            sums[parts[1].lstrip("*")] = parts[0]
    return sums


def strip_dts_comments(text: str) -> str:
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    text = re.sub(r"//.*", "", text)
    return text


def build_dtb(kernel_dir: pathlib.Path, dts_rel: str, out_dtb: pathlib.Path) -> None:
    dts = kernel_dir / dts_rel
    if not dts.is_file():
        raise SystemExit(f"DTS not found: {dts}")
    if "mmc-hs400-1_8v" in strip_dts_comments(dts.read_text()):
        raise SystemExit(
            f"ABORT: {dts} has active mmc-hs400-1_8v! "
            "On JMSD200A (BJTD4R eMMC), HS400 hangs during dump_dmesg writes. "
            "Use linux-amlogic-sc2 branch jmsd200a-v7.3.9-b3 (>= 05ddaf5d2)."
        )
    with tempfile.TemporaryDirectory(prefix="jmsd_dtb_") as td:
        pp = pathlib.Path(td) / "board.dts.pp"
        subprocess.run(
            [
                "cpp", "-nostdinc",
                f"-I{kernel_dir / 'include'}",
                f"-I{kernel_dir / 'arch/arm64/boot/dts/amlogic'}",
                f"-I{kernel_dir / 'scripts/dtc/include-prefixes'}",
                "-undef", "-x", "assembler-with-cpp",
                str(dts), str(pp),
            ],
            check=True,
        )
        res = subprocess.run(
            ["dtc", "-I", "dts", "-O", "dtb", "-p", "16384", "-o", str(out_dtb), str(pp)],
            capture_output=True, text=True, check=True,
        )
        for line in res.stderr.splitlines():
            if not any(w in line for w in ("unit_address", "avoid_unnecessary", "alias_paths")):
                print(line, file=sys.stderr)
    print(f"Built DTB: {out_dtb} ({out_dtb.stat().st_size} B, sha256={sha256_file(out_dtb)})")


def build_usb_boot_img(
    boot_ml: pathlib.Path,
    modules_tar: pathlib.Path,
    mkbootv2: pathlib.Path,
    out_img: pathlib.Path,
) -> None:
    with tempfile.TemporaryDirectory(prefix="jmsd_usb_boot_") as td:
        td_p = pathlib.Path(td)
        ir = td_p / "ir"
        (ir / "bin").mkdir(parents=True)
        (ir / "lib" / "modules").mkdir(parents=True)

        data = boot_ml.read_bytes()
        magic, ksz, _, rsz, _, _, _, _, page, ver, _ = struct.unpack_from("<8s10I", data, 0)
        if magic != b"ANDROID!" or ver != 2:
            raise RuntimeError(f"Expected ANDROID! v2 boot-ml.img (got {magic!r} v{ver})")
        kernel_gz = td_p / "kernel.gz"
        kernel_gz.write_bytes(data[page:page + ksz])

        roff = page + ((ksz + page - 1) // page) * page
        cpio = gzip.decompress(data[roff:roff + rsz])
        pos = 0
        got_bb = False
        while pos + 110 <= len(cpio):
            assert cpio[pos:pos + 6] == b"070701"
            hdr = cpio[pos:pos + 110]
            fsz = int(hdr[54:62], 16)
            nsz = int(hdr[94:102], 16)
            name = cpio[pos + 110:pos + 110 + nsz - 1].decode("utf-8")
            ds = pos + 110 + nsz
            ds += (-ds) % 4
            body = cpio[ds:ds + fsz]
            pos = ds + fsz
            pos += (-pos) % 4
            if name == "TRAILER!!!":
                break
            if name == "bin/busybox":
                bb = ir / "bin" / "busybox"
                bb.write_bytes(body)
                os.chmod(bb, 0o755)
                got_bb = True
                break
        if not got_bb:
            raise RuntimeError("bin/busybox not found inside boot-ml.img initramfs")

        found = {}
        with tarfile.open(modules_tar, "r:gz") as tf:
            for member in tf.getmembers():
                base = os.path.basename(member.name)
                if base in USB_MODULES and member.isfile():
                    found[base] = tf.extractfile(member).read()
        missing = [m for m in USB_MODULES if m not in found]
        if missing:
            raise RuntimeError(f"Missing USB modules in {modules_tar}: {missing}")
        for m in USB_MODULES:
            (ir / "lib" / "modules" / m).write_bytes(found[m])
        (ir / "lib" / "modules" / "modules.order").write_text("\n".join(USB_MODULES) + "\n")

        (ir / "init").write_text(INIT_SCRIPT)
        os.chmod(ir / "init", 0o755)
        (ir / "MODES").write_text(
            "bin 755\nbin/busybox 755\ninit 755\nlib 755\nlib/modules 755\nlib/modules/modules.order 644\n"
        )

        cpio_gz = td_p / "initramfs-usb.cpio.gz"
        subprocess.run(
            [sys.executable, str(mkbootv2), "cpio", str(ir), str(cpio_gz),
             "--dev", "dev/console:c:5:1", "--dev", "dev/null:c:1:3"],
            check=True,
        )
        subprocess.run(
            [sys.executable, str(mkbootv2), "image", str(kernel_gz), str(cpio_gz), str(out_img)],
            check=True,
        )
    print(f"Built USB boot image: {out_img} ({out_img.stat().st_size} B, sha256={sha256_file(out_img)})")


def main() -> None:
    ap = argparse.ArgumentParser(description="Build JMSD200A beta3 USB dual-boot artifacts")
    ap.add_argument("--images-repo", type=pathlib.Path, default=pathlib.Path("../linux-amlogic-sc2-images"))
    ap.add_argument("--zip", type=pathlib.Path, default=None, help="Path to jmsc200a-linux[-desktop]-0.1.0-beta3[.1].zip")
    ap.add_argument("--desktop", action="store_true", help="Prefer upstream beta3.1 Desktop ZIP (Mesa jmsc1, labwc jmsc2, Kodi 22, greetd)")
    ap.add_argument("--no-cec-dtb", action="store_true", help="Do not substitute CEC-enabled prebuilt/jmsd200a-b3-hs200.dtb")
    ap.add_argument("--kernel-dir", type=pathlib.Path, default=pathlib.Path("../linux-amlogic-sc2"))
    ap.add_argument("--dts", default="arch/arm64/boot/dts/amlogic/meson-sc2-s905x4-jio-jmsd200a.dts")
    ap.add_argument("--out", type=pathlib.Path, default=pathlib.Path("out"))
    args = ap.parse_args()

    if args.zip:
        zip_path = args.zip
    else:
        candidates = (
            [
                args.images_repo / "zips" / "3.1" / "jmsc200a-linux-desktop-0.1.0-beta3.1.zip",
                args.images_repo / "jmsc200a-linux-desktop-0.1.0-beta3.1.zip",
            ]
            if args.desktop
            else [
                args.images_repo / "zips" / "3.1" / "jmsc200a-linux-desktop-0.1.0-beta3.1.zip",
                args.images_repo / "zips" / "3.1" / "jmsc200a-linux-0.1.0-beta3.1.zip",
                args.images_repo / "zips" / "jmsc200a-linux-0.1.0-beta3.zip",
                args.images_repo / "jmsc200a-linux-0.1.0-beta3.zip",
            ]
        )
        zip_path = next((c for c in candidates if c.is_file()), candidates[0])
    print(f"Using upstream ZIP: {zip_path}")
    local_mkboot = pathlib.Path(__file__).resolve().parent.parent / "tools" / "mkbootv2.py"
    mkbootv2 = local_mkboot if local_mkboot.is_file() else (args.images_repo / "build" / "mkbootv2.py")
    for req in ("debugfs", "cpp", "dtc"):
        if not shutil.which(req):
            raise SystemExit(f"Missing required host tool: {req}")
    if not zip_path.is_file():
        raise SystemExit(f"Release zip not found: {zip_path}")
    if not mkbootv2.is_file():
        raise SystemExit(f"mkbootv2.py not found: {mkbootv2}")

    args.out.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(zip_path) as zf:
        names = zf.namelist()
        prefix = next(n.split("/")[0] for n in names if n.endswith("/SHA256SUMS"))
        sums = parse_sums(zf.read(f"{prefix}/SHA256SUMS").decode())

        with tempfile.TemporaryDirectory(prefix="jmsd_b3_extract_") as td:
            td_p = pathlib.Path(td)
            needed = {
                "images/boot-ml.img": td_p / "boot-ml.img",
                "images/rescue.img": td_p / "rescue.img",
                "box/jmsc200a-env": args.out / "jmsc200a-env",
            }
            for rel, dst in needed.items():
                arc = f"{prefix}/{rel}"
                print(f"Extracting {arc} ...")
                with zf.open(arc) as src, dst.open("wb") as out:
                    shutil.copyfileobj(src, out, length=1 << 20)
                if rel in sums:
                    got = sha256_file(dst)
                    if got != sums[rel]:
                        raise SystemExit(f"SHA-256 mismatch for {rel}: got {got}, want {sums[rel]}")
            os.chmod(args.out / "jmsc200a-env", 0o755)

            rescue = td_p / "rescue.img"
            ls_out = subprocess.run(
                ["debugfs", "-R", "ls /debian/var/lib/jmsc200a/payload", str(rescue)],
                capture_output=True, text=True, check=True,
            ).stdout
            mod_name = next((t for t in ls_out.split() if re.fullmatch(r"modules-.*\.tar\.gz", t)), None)
            if not mod_name:
                raise SystemExit(f"modules-*.tar.gz not found in rescue.img payload:\n{ls_out}")

            for fname in ("main-rootfs.tar.gz", mod_name):
                dst = args.out / fname
                print(f"Dumping {fname} from rescue.img ...")
                subprocess.run(
                    ["debugfs", "-R", f"dump /debian/var/lib/jmsc200a/payload/{fname} {dst}", str(rescue)],
                    check=True,
                )
            rescue.unlink()

            print("Extracting RPMB_EMU=OFF tee-supplicant from main-rootfs.tar.gz ...")
            with tarfile.open(args.out / "main-rootfs.tar.gz", "r:gz") as tf:
                tee_bin = tf.extractfile("./usr/local/sbin/tee-supplicant").read()
                tee_lic = tf.extractfile("./usr/local/share/doc/optee-client/LICENSE").read()
            if b"ioctl_emu" in tee_bin:
                raise SystemExit("ABORT: extracted tee-supplicant contains RPMB emulation (ioctl_emu)!")
            if b"/dev/mmcblk%urpmb" not in tee_bin:
                raise SystemExit("ABORT: extracted tee-supplicant lacks real RPMB access!")
            (args.out / "tee-supplicant").write_bytes(tee_bin)
            os.chmod(args.out / "tee-supplicant", 0o755)
            (args.out / "optee-client-LICENSE").write_bytes(tee_lic)

            prebuilt_cec_dtb = pathlib.Path(__file__).resolve().parent.parent / "prebuilt" / "jmsd200a-b3-hs200.dtb"
            dts_text = (args.kernel_dir / args.dts).read_text() if (args.kernel_dir / args.dts).is_file() else ""
            if not args.no_cec_dtb and prebuilt_cec_dtb.is_file() and "fe044000" not in dts_text and "aocec" not in dts_text:
                shutil.copy2(prebuilt_cec_dtb, args.out / "jmsd200a-b3-hs200.dtb")
                print(f"Copied CEC-enabled DTB: {prebuilt_cec_dtb} -> {args.out / 'jmsd200a-b3-hs200.dtb'}")
            else:
                build_dtb(args.kernel_dir, args.dts, args.out / "jmsd200a-b3-hs200.dtb")
            build_usb_boot_img(td_p / "boot-ml.img", args.out / mod_name, mkbootv2, args.out / "boot-ml-usb-b3.img")

    # Write SHA256SUMS manifest
    lines = []
    for p in sorted(args.out.iterdir()):
        if p.is_file() and p.name != "SHA256SUMS":
            lines.append(f"{sha256_file(p)}  {p.name}")
    (args.out / "SHA256SUMS").write_text("\n".join(lines) + "\n")
    print(f"\nALL ARTIFACTS READY in {args.out} (SHA256SUMS written).")


if __name__ == "__main__":
    main()
