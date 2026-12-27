#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Safely flash ONLY the inactive boot slot (boot_a when Android runs on _b, or
# vice versa) with boot-ml-usb-b3.img @ +0 and jmsd200a-b3-hs200.dtb @ +48 MiB,
# zero the +56..+64 MiB log window, and SHA-256 readback verify both writes.
#
# Dry-run by default! Pass --yes to write.
set -euo pipefail

SERIAL=""
ARTIFACTS="./out"
DO_WRITE=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --serial) SERIAL="$2"; shift 2 ;;
        --stb-ip) SERIAL="${2}:5555"; shift 2 ;;
        --artifacts) ARTIFACTS="$2"; shift 2 ;;
        --yes) DO_WRITE=true; shift ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

[ -n "$SERIAL" ] || { echo "Provide --stb-ip <ip> or --serial <adb-serial>" >&2; exit 2; }
IMG="$ARTIFACTS/boot-ml-usb-b3.img"
DTB="$ARTIFACTS/jmsd200a-b3-hs200.dtb"
[ -f "$IMG" ] || { echo "Missing $IMG" >&2; exit 1; }
[ -f "$DTB" ] || { echo "Missing $DTB" >&2; exit 1; }

adb connect "$SERIAL" >/dev/null 2>&1 || true

ID_OUT="$(adb -s "$SERIAL" shell "su -c id" | tr -d '\r')"
echo "$ID_OUT" | grep -q "uid=0" || { echo "ABORT: root shell required (got: $ID_OUT)" >&2; exit 1; }

SLOT="$(adb -s "$SERIAL" shell "getprop ro.boot.slot_suffix" | tr -d '\r\n')"
case "$SLOT" in
    _b) TARGET="boot_a" ;;
    _a) TARGET="boot_b" ;;
    *) echo "ABORT: unexpected ro.boot.slot_suffix='$SLOT'" >&2; exit 1 ;;
esac

RESCUE_PATH="/cache/rescue${SLOT}.img"
RESCUE_LS="$(adb -s "$SERIAL" shell "su -c 'ls -l $RESCUE_PATH 2>&1'" | tr -d '\r')"
echo "Active Android slot : $SLOT"
echo "Inactive target slot: $TARGET (active boot${SLOT} untouched)"
echo "Rescue image check  : $RESCUE_LS"
echo "$RESCUE_LS" | grep -q "$RESCUE_PATH" || echo "WARNING: $RESCUE_PATH not found — verify rescue backup before flashing!"

IMG_SZ="$(stat -c %s "$IMG")"
DTB_SZ="$(stat -c %s "$DTB")"
IMG_SHA="$(sha256sum "$IMG" | awk '{print $1}')"
DTB_SHA="$(sha256sum "$DTB" | awk '{print $1}')"
echo "Kernel img: $IMG ($IMG_SZ B, sha256=$IMG_SHA)"
echo "Board DTB : $DTB ($DTB_SZ B, sha256=$DTB_SHA)"

if [ "$DO_WRITE" != true ]; then
    echo ""
    echo "DRY RUN ONLY — nothing written. Re-run with --yes to flash $TARGET."
    exit 0
fi

adb -s "$SERIAL" push "$IMG" /data/local/tmp/jmsd_boot_usb.img
adb -s "$SERIAL" push "$DTB" /data/local/tmp/jmsd_board.dtb

adb -s "$SERIAL" shell "su -c '
set -e
DEV=/dev/block/by-name/$TARGET
[ -e \"\$DEV\" ] || { echo MISSING \$DEV; exit 1; }
dd if=/data/local/tmp/jmsd_boot_usb.img of=\$DEV bs=1048576 seek=0 conv=notrunc
dd if=/data/local/tmp/jmsd_board.dtb of=\$DEV bs=1048576 seek=48 conv=notrunc
dd if=/dev/zero of=\$DEV bs=1048576 seek=56 count=8 conv=notrunc
sync
rm -f /data/local/tmp/jmsd_boot_usb.img /data/local/tmp/jmsd_board.dtb
GOT_IMG=\$(dd if=\$DEV bs=1048576 count=16 2>/dev/null | head -c $IMG_SZ | sha256sum | cut -d\" \" -f1)
GOT_DTB=\$(dd if=\$DEV bs=1048576 skip=48 count=1 2>/dev/null | head -c $DTB_SZ | sha256sum | cut -d\" \" -f1)
echo READBACK_IMG=\$GOT_IMG
echo READBACK_DTB=\$GOT_DTB
[ \"\$GOT_IMG\" = \"$IMG_SHA\" ] || { echo IMG SHA MISMATCH; exit 1; }
[ \"\$GOT_DTB\" = \"$DTB_SHA\" ] || { echo DTB SHA MISMATCH; exit 1; }
echo FLASH_VERIFY_OK
'"
