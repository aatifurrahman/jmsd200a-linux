#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Standalone Option B one-shot launcher: boot USB Debian 13 from rooted Android.

Reads the box's live 8 MiB env, validates CRC32 + lock=10100000 + active slot,
marks ALL Android partitions except the inactive target boot slot as RO=1,
arms a one-shot bootcmd (restores `run storeboot` and saveenv before bootm),
writes via `jmsc200a-env write`, and reboots.

Every reboot/power-cycle inside Debian returns automatically to Android.
"""
import argparse
import hashlib
import pathlib
import struct
import subprocess
import tempfile
import zlib

ENV_COPY_SIZE = 0x10000
ENV_OFFSETS = (0x0, 0x10000)
ENV_DEV_SIZE = 0x800000


def run(cmd, timeout=30):
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    return p.returncode, p.stdout, p.stderr


def adb_root(serial: str, cmd: str, timeout=30):
    return run(["adb", "-s", serial, "shell", f"su -c '{cmd}'"], timeout=timeout)


def parse_env_copy(buf: bytes):
    if len(buf) != ENV_COPY_SIZE:
        return False, {}, []
    stored_crc = struct.unpack_from("<I", buf, 0)[0]
    calc_crc = zlib.crc32(buf[4:]) & 0xFFFFFFFF
    data, order, pos = {}, [], 4
    while pos < ENV_COPY_SIZE and buf[pos] != 0:
        end = buf.find(b"\x00", pos)
        if end == -1:
            return False, {}, []
        item = buf[pos:end].decode("utf-8", errors="replace")
        if "=" in item:
            k, v = item.split("=", 1)
            if k not in data:
                order.append(k)
            data[k] = v
        pos = end + 1
    return stored_crc == calc_crc, data, order


def build_env_copy(env: dict, order: list) -> bytes:
    body, seen = bytearray(), set()
    for k in order + list(env.keys()):
        if k in env and k not in seen:
            body += f"{k}={env[k]}".encode("utf-8") + b"\x00"
            seen.add(k)
    body += b"\x00"
    if len(body) > ENV_COPY_SIZE - 4:
        raise RuntimeError(f"U-Boot env overflow: {len(body)} > {ENV_COPY_SIZE - 4}")
    padded = bytes(body) + b"\x00" * (ENV_COPY_SIZE - 4 - len(body))
    return struct.pack("<I", zlib.crc32(padded) & 0xFFFFFFFF) + padded


def build_blkdevparts(part_lines: str, target_boot: str) -> str:
    items = []
    for raw in part_lines.splitlines():
        raw = raw.strip()
        if not raw:
            continue
        _, name, st_s, sz_s = raw.split(":")
        st, sz = int(st_s), int(sz_s)
        if st % 2 or sz % 2:
            raise RuntimeError(f"Misaligned partition {name}: start={st} size={sz}")
        ro = "" if name == target_boot else "ro"
        items.append(f"{sz // 2}K@{st // 2}K({name}){ro}")
    out = "blkdevparts=mmcblk0:" + ",".join(items)
    other = "boot_b" if target_boot == "boot_a" else "boot_a"
    if f"({target_boot})," not in out + "," or f"({other})ro," not in out + ",":
        raise RuntimeError("Generated blkdevparts failed slot RO/RW self-check.")
    return out


def build_oneshot_env(raw_env: bytes, part_lines: str, usb_uuid: str, extra_args: str = ""):
    if len(raw_env) != ENV_DEV_SIZE:
        raise RuntimeError(f"Unexpected env size: {len(raw_env)} (expected {ENV_DEV_SIZE})")
    ok0, env, order = parse_env_copy(raw_env[:ENV_COPY_SIZE])
    if not ok0:
        raise RuntimeError("Live env copy 0 CRC invalid; aborting.")
    if env.get("lock") != "10100000":
        raise RuntimeError(f"Bootloader lock={env.get('lock')!r} != '10100000'; aborting.")
    slot = env.get("active_slot")
    if slot not in ("_a", "_b"):
        raise RuntimeError(f"Invalid active_slot={slot!r}; aborting.")
    for req in ("storeboot", "common_dtb_load", "storeargs"):
        if req not in env:
            raise RuntimeError(f"Live env missing {req!r}; aborting.")
    if env.get("loadaddr_kernel") != "0x3080000" or env.get("dtb_mem_addr") != "0x1000000":
        raise RuntimeError("Unexpected loadaddr_kernel or dtb_mem_addr in live env.")

    target_boot = "boot_a" if slot == "_b" else "boot_b"
    ml_usb_parts = build_blkdevparts(part_lines, target_boot)
    extra = f" {extra_args.strip()}" if extra_args.strip() else ""
    ml_usb_args = (
        "console=ttyS0,921600n8 console=tty0 rw panic=10 loglevel=7 "
        "clk_ignore_unused pd_ignore_unused coherent_pool=2M "
        f"jkernel=mainline jboot={target_boot} jroot_uuid={usb_uuid}{extra}"
    )
    linux_usb_cmd = (
        "setenv bootcmd run storeboot; saveenv; "
        'if test "${outputmode}" = "576cvbs"; then setenv outputmode 1080p60hz; setenv hdmimode 1080p60hz; setenv vout_init enable; fi; '
        f"if store read ${{dtb_mem_addr}} {target_boot} 0x3000000 0x40000; then "
        f"if store read ${{loadaddr_kernel}} {target_boot} 0 0x1800000; then "
        "fdt addr ${dtb_mem_addr}; "
        "setenv bootargs ${ml_usb_args} ${ml_usb_parts} mac=${mac}; "
        "bootm ${loadaddr_kernel}; fi; fi; "
        "run common_dtb_load; run storeargs; run storeboot"
    )
    for k, v in (("ml_usb_parts", ml_usb_parts), ("ml_usb_args", ml_usb_args),
                 ("linux_usb_cmd", linux_usb_cmd), ("bootcmd", "run linux_usb_cmd; run storeboot")):
        if k not in env:
            order.append(k)
        env[k] = v

    copy = build_env_copy(env, order)
    buf = bytearray(raw_env)
    for off in ENV_OFFSETS:
        buf[off:off + ENV_COPY_SIZE] = copy
    new_bytes = bytes(buf)
    ok_a, _, _ = parse_env_copy(new_bytes[:ENV_COPY_SIZE])
    ok_b, _, _ = parse_env_copy(new_bytes[ENV_COPY_SIZE:2 * ENV_COPY_SIZE])
    if not (ok_a and ok_b) or new_bytes[:ENV_COPY_SIZE] != new_bytes[ENV_COPY_SIZE:2 * ENV_COPY_SIZE]:
        raise RuntimeError("Generated env failed CRC/copy-identity check.")
    return new_bytes, target_boot, hashlib.md5(raw_env).hexdigest(), hashlib.md5(new_bytes).hexdigest()


def main() -> None:
    ap = argparse.ArgumentParser(description="Option B one-shot USB Debian 13 launcher")
    ap.add_argument("--stb-ip", default=None)
    ap.add_argument("--serial", default=None)
    ap.add_argument("--uuid", required=True, help="ext4 UUID of LABEL=jmsd-root USB partition")
    ap.add_argument("--extra-args", default="", help="Optional extra kernel cmdline args (e.g. usb-storage.quirks=0bc2:2312:u)")
    ap.add_argument("--env-tool", type=pathlib.Path, default=None, help="Path to jmsc200a-env (auto-detected in prebuilt/ or out/)")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    repo_root = pathlib.Path(__file__).resolve().parent.parent
    if args.env_tool is None:
        for cand in (repo_root / "prebuilt" / "jmsc200a-env", repo_root / "out" / "jmsc200a-env", pathlib.Path("out/jmsc200a-env")):
            if cand.is_file():
                args.env_tool = cand
                break
        else:
            args.env_tool = repo_root / "prebuilt" / "jmsc200a-env"

    serial = args.serial or (f"{args.stb_ip}:5555" if args.stb_ip else None)
    if not serial:
        raise SystemExit("Provide --stb-ip <ip> or --serial <adb-serial>")
    if not args.env_tool.is_file():
        raise SystemExit(f"Missing jmsc200a-env: {args.env_tool} (run scripts/01_build_artifacts.py)")

    run(["adb", "connect", serial], timeout=15)
    rc, id_out, _ = adb_root(serial, "id", timeout=10)
    if rc != 0 or "uid=0" not in id_out:
        raise SystemExit(f"Root shell required (got: {id_out.strip()})")

    _, slot, _ = run(["adb", "-s", serial, "shell", "getprop ro.boot.slot_suffix"], timeout=10)
    slot = slot.strip()
    if slot not in ("_a", "_b"):
        raise SystemExit(f"Unexpected slot: {slot!r}")
    target = "boot_a" if slot == "_b" else "boot_b"

    _, chk, _ = adb_root(
        serial,
        f"BN=/dev/block/by-name/{target}; "
        "KM=$(dd if=$BN bs=1 count=8 2>/dev/null); "
        "DM=$(dd if=$BN bs=1M skip=48 count=1 2>/dev/null | dd bs=1 count=4 2>/dev/null | od -An -tx1 | tr -d \" \\n\"); "
        "echo KM=$KM; echo DM=$DM",
        timeout=15,
    )
    info = dict(line.strip().split("=", 1) for line in chk.splitlines() if "=" in line)
    if info.get("KM") != "ANDROID!" or info.get("DM") != "d00dfeed":
        raise SystemExit(f"{target} missing ANDROID!@0 or DTB@48M (got {info})")

    _, part_lines, _ = adb_root(
        serial,
        "for d in /sys/block/mmcblk0/*/partition; do p=${d%/partition}; "
        "echo \"$(cat $d):${p##*/}:$(cat $p/start):$(cat $p/size)\"; done | sort -n -t: -k1,1",
        timeout=15,
    )

    with tempfile.TemporaryDirectory(prefix="jmsd_oneshot_") as td:
        live_p = pathlib.Path(td) / "env_live.img"
        new_p = pathlib.Path(td) / "env_oneshot.img"
        adb_root(serial, "dd if=/dev/block/by-name/env of=/data/local/tmp/jmsd_env_live.img bs=1M count=8 2>/dev/null", 30)
        rc, _, err = run(["adb", "-s", serial, "pull", "/data/local/tmp/jmsd_env_live.img", str(live_p)], 30)
        adb_root(serial, "rm -f /data/local/tmp/jmsd_env_live.img", 10)
        if rc != 0:
            raise SystemExit(f"Failed to pull live env: {err}")

        new_bytes, target_boot, live_md5, new_md5 = build_oneshot_env(live_p.read_bytes(), part_lines, args.uuid, args.extra_args)
        new_p.write_bytes(new_bytes)
        print(f"Prepared one-shot env for {target_boot} (live md5={live_md5}, new md5={new_md5})")
        if args.dry_run:
            print("DRY RUN — env untouched, STB not rebooted.")
            return

        remote_tool = "/data/local/tmp/jmsc200a-env"
        remote_env = "/data/local/tmp/jmsd_env_oneshot.img"
        run(["adb", "-s", serial, "push", str(args.env_tool), remote_tool], 30)
        run(["adb", "-s", serial, "push", str(new_p), remote_env], 30)
        rc, out, err = adb_root(
            serial,
            f"set -e; chmod 755 {remote_tool}; "
            f"{remote_tool} check {remote_env}; "
            f"{remote_tool} write /dev/block/by-name/env {remote_env} {live_md5}; "
            f"{remote_tool} check /dev/block/by-name/env; "
            f"rm -f {remote_env}; sync; sleep 1; reboot",
            timeout=45,
        )
        print(out.strip() or err.strip() or "Reboot sent.")
        if rc != 0:
            raise SystemExit(rc)


if __name__ == "__main__":
    main()
