#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Induct non-redistributable OEM wireless firmware locally into ./firmware/
# (gitignored). Supports copying from an existing backup folder OR directly
# from a rooted JMSD200A over ADB.
#
# Wi-Fi (rtw8822c_*): copied from host /lib/firmware/rtw88/ (decompresses .zst)
#                     or from --from-backup/rtw88/.
# BT    (rtl8822cs_*): copied from --from-backup (raw or .bin) or --from-adb.
# VDEC  (video_ucode.bin + OP-TEE TA): inducted ON-BOX read-only on first boot
#       via `sudo /usr/local/sbin/jmsd200a-vendorfw --super /dev/super`.
set -euo pipefail

FROM_BACKUP=""
ADB_TARGET=""
OUT_DIR="./firmware"
USE_HOST_RTW88=true

while [[ $# -gt 0 ]]; do
    case "$1" in
        --from-backup) FROM_BACKUP="$2"; shift 2 ;;
        --from-adb) ADB_TARGET="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        --no-host-rtw88) USE_HOST_RTW88=false; shift ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

mkdir -p "$OUT_DIR/rtw88" "$OUT_DIR/rtl_bt"

# 1. Wi-Fi firmware (rtw8822c_fw.bin + optional rtw8822c_wow_fw.bin)
for f in rtw8822c_fw.bin rtw8822c_wow_fw.bin; do
    if [ -n "$FROM_BACKUP" ] && [ -f "$FROM_BACKUP/rtw88/$f" ]; then
        install -m 644 "$FROM_BACKUP/rtw88/$f" "$OUT_DIR/rtw88/$f"
    elif [ -n "$FROM_BACKUP" ] && [ -f "$FROM_BACKUP/$f" ]; then
        install -m 644 "$FROM_BACKUP/$f" "$OUT_DIR/rtw88/$f"
    elif [ "$USE_HOST_RTW88" = true ] && [ -f "/lib/firmware/rtw88/$f" ]; then
        install -m 644 "/lib/firmware/rtw88/$f" "$OUT_DIR/rtw88/$f"
    elif [ "$USE_HOST_RTW88" = true ] && [ -f "/lib/firmware/rtw88/$f.zst" ] && command -v zstd >/dev/null; then
        zstd -d -f -q -o "$OUT_DIR/rtw88/$f" "/lib/firmware/rtw88/$f.zst"
        chmod 644 "$OUT_DIR/rtw88/$f"
    fi
done

# 2. Bluetooth firmware (rtl8822cs_fw.bin + rtl8822cs_config.bin)
if [ -n "$FROM_BACKUP" ]; then
    for pair in "rtl8822cs_fw:rtl8822cs_fw.bin" "rtl8822cs_config:rtl8822cs_config.bin"; do
        raw="${pair%%:*}"; bin="${pair##*:}"
        if [ -f "$FROM_BACKUP/rtl_bt/$bin" ]; then
            install -m 644 "$FROM_BACKUP/rtl_bt/$bin" "$OUT_DIR/rtl_bt/$bin"
        elif [ -f "$FROM_BACKUP/$bin" ]; then
            install -m 644 "$FROM_BACKUP/$bin" "$OUT_DIR/rtl_bt/$bin"
        elif [ -f "$FROM_BACKUP/$raw" ]; then
            install -m 644 "$FROM_BACKUP/$raw" "$OUT_DIR/rtl_bt/$bin"
        else
            echo "WARN: $raw / $bin not found in $FROM_BACKUP" >&2
        fi
    done
elif [ -n "$ADB_TARGET" ]; then
    SERIAL="$ADB_TARGET"
    [[ "$SERIAL" == *:* ]] || SERIAL="${SERIAL}:5555"
    adb connect "$SERIAL" >/dev/null 2>&1 || true
    echo "Pulling RTL8822CS BT firmware from rooted Android ($SERIAL) ..."
    for pair in "rtl8822cs_fw:rtl8822cs_fw.bin" "rtl8822cs_config:rtl8822cs_config.bin"; do
        raw="${pair%%:*}"; bin="${pair##*:}"
        adb -s "$SERIAL" shell "su -c 'cat /vendor/firmware/$raw'" > "$OUT_DIR/rtl_bt/$bin"
        chmod 644 "$OUT_DIR/rtl_bt/$bin"
    done
else
    echo "NOTE: pass --from-backup <dir> or --from-adb <stb-ip> to induct RTL8822CS BT firmware."
fi

echo "=== Inducted firmware in $OUT_DIR ==="
ls -lh "$OUT_DIR/rtw88/" "$OUT_DIR/rtl_bt/"
echo ""
echo "Reminder: VDEC firmware (video_ucode.bin + OP-TEE TA) is NEVER stored on the PC;"
echo "          it is copied read-only on first boot via:"
echo "            sudo /usr/local/sbin/jmsd200a-vendorfw --super /dev/super"
