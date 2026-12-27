#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Unified PC-side entry point for jmsd200a-linux (works from both the source
# repo and an unpacked release zip).
#
# Subcommands:
#   ./install.sh --verify
#   ./install.sh --check --stb-ip <IP>
#   ./install.sh --backup --stb-ip <IP> --out <dir> [--skip-super]
#   ./install.sh --dmesg --stb-ip <IP>
#   ./install.sh --restore-android-env --stb-ip <IP>
#   ./install.sh --flash-boot --stb-ip <IP> [--yes]
#   ./install.sh --boot-usb --stb-ip <IP> --uuid <UUID> [--dry-run]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODE=""
STB_IP=""
OUT_DIR=""
USB_UUID=""
YES_FLAG=false
DRY_RUN=false
SKIP_SUPER=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --verify) MODE="verify"; shift ;;
        --check) MODE="check"; shift ;;
        --backup) MODE="backup"; shift ;;
        --dmesg) MODE="dmesg"; shift ;;
        --restore-android-env) MODE="restore-env"; shift ;;
        --flash-boot) MODE="flash-boot"; shift ;;
        --boot-usb) MODE="boot-usb"; shift ;;
        --stb-ip) STB_IP="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        --uuid) USB_UUID="$2"; shift 2 ;;
        --yes) YES_FLAG=true; shift ;;
        --dry-run) DRY_RUN=true; shift ;;
        --skip-super) SKIP_SUPER=true; shift ;;
        -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

[ -n "$MODE" ] || { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

find_artifacts_dir() {
    for d in "$ROOT_DIR/images" "$ROOT_DIR/prebuilt" "$ROOT_DIR/out"; do
        [ -f "$d/boot-ml-usb-b3.img" ] && { echo "$d"; return 0; }
    done
    echo ""
    return 1
}

find_env_tool() {
    for p in "$ROOT_DIR/box/jmsc200a-env" "$ROOT_DIR/prebuilt/jmsc200a-env" "$ROOT_DIR/out/jmsc200a-env"; do
        [ -f "$p" ] && { echo "$p"; return 0; }
    done
    echo ""
    return 1
}

push_box_tools() {
    local serial="$1"
    local envtool
    envtool="$(find_env_tool)" || { echo "Missing jmsc200a-env (check box/ or prebuilt/)" >&2; exit 1; }
    adb connect "$serial" >/dev/null 2>&1 || true
    adb -s "$serial" shell "rm -rf /data/local/tmp/jmsd200a && mkdir -p /data/local/tmp/jmsd200a"
    adb -s "$serial" push "$ROOT_DIR/box/slot.sh" "$ROOT_DIR/box/check.sh" "$ROOT_DIR/box/backup.sh" "$ROOT_DIR/box/restore-env-stock.sh" "$envtool" /data/local/tmp/jmsd200a/ >/dev/null
    adb -s "$serial" shell "chmod 755 /data/local/tmp/jmsd200a/*"
}

case "$MODE" in
verify)
    if [ -f "$ROOT_DIR/SHA256SUMS" ]; then
        (cd "$ROOT_DIR" && sha256sum -c SHA256SUMS)
    elif [ -f "$ROOT_DIR/prebuilt/SHA256SUMS" ]; then
        (cd "$ROOT_DIR/prebuilt" && sha256sum -c SHA256SUMS)
    else
        echo "No SHA256SUMS found." >&2; exit 1
    fi
    ;;
check)
    [ -n "$STB_IP" ] || { echo "Provide --stb-ip <IP>" >&2; exit 2; }
    SERIAL="${STB_IP}:5555"
    push_box_tools "$SERIAL"
    adb -s "$SERIAL" shell "su -c 'sh /data/local/tmp/jmsd200a/check.sh /data/local/tmp/jmsd200a'"
    ;;
backup)
    [ -n "$STB_IP" ] && [ -n "$OUT_DIR" ] || { echo "Provide --stb-ip <IP> --out <dir>" >&2; exit 2; }
    SERIAL="${STB_IP}:5555"
    push_box_tools "$SERIAL"
    EXTRA=""
    [ "$SKIP_SUPER" = true ] && EXTRA="--skip-super"
    adb -s "$SERIAL" shell "su -c 'sh /data/local/tmp/jmsd200a/backup.sh /data/local/tmp/jmsd200a $EXTRA'"
    mkdir -p "$OUT_DIR"
    echo "Pulling verified backup to $OUT_DIR ..."
    adb -s "$SERIAL" pull /data/local/tmp/jmsd200a/backup/. "$OUT_DIR/"
    adb -s "$SERIAL" shell "su -c 'rm -rf /data/local/tmp/jmsd200a/backup'"
    (cd "$OUT_DIR" && sha256sum -c SHA256SUMS)
    echo "BACKUP PULLED & VERIFIED: $OUT_DIR"
    ;;
dmesg)
    [ -n "$STB_IP" ] || { echo "Provide --stb-ip <IP>" >&2; exit 2; }
    SERIAL="${STB_IP}:5555"
    push_box_tools "$SERIAL"
    adb -s "$SERIAL" shell "su -c 'sh /data/local/tmp/jmsd200a/restore-env-stock.sh /data/local/tmp/jmsd200a dmesg'"
    ;;
restore-env)
    [ -n "$STB_IP" ] || { echo "Provide --stb-ip <IP>" >&2; exit 2; }
    SERIAL="${STB_IP}:5555"
    push_box_tools "$SERIAL"
    adb -s "$SERIAL" shell "su -c 'sh /data/local/tmp/jmsd200a/restore-env-stock.sh /data/local/tmp/jmsd200a reset'"
    ;;
flash-boot)
    [ -n "$STB_IP" ] || { echo "Provide --stb-ip <IP>" >&2; exit 2; }
    ART="$(find_artifacts_dir)" || { echo "Missing boot-ml-usb-b3.img (check images/ or prebuilt/)" >&2; exit 1; }
    ARGS=(--stb-ip "$STB_IP" --artifacts "$ART")
    [ "$YES_FLAG" = true ] && ARGS+=(--yes)
    bash "$ROOT_DIR/scripts/03_flash_boot_a.sh" "${ARGS[@]}"
    ;;
boot-usb)
    [ -n "$STB_IP" ] && [ -n "$USB_UUID" ] || { echo "Provide --stb-ip <IP> --uuid <UUID>" >&2; exit 2; }
    ENVTOOL="$(find_env_tool)" || { echo "Missing jmsc200a-env" >&2; exit 1; }
    ARGS=(--stb-ip "$STB_IP" --uuid "$USB_UUID" --env-tool "$ENVTOOL")
    [ "$DRY_RUN" = true ] && ARGS+=(--dry-run)
    python3 "$ROOT_DIR/scripts/04_boot_usb_oneshot.py" "${ARGS[@]}"
    ;;
esac
