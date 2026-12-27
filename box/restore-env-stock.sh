#!/system/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Rescue / diagnostic helper for rooted Android on JMSD200A:
#   sh restore-env-stock.sh DIR dmesg   -> read DMESG-ML (+56M) & crumb (+60M) from inactive boot slot
#   sh restore-env-stock.sh DIR reset   -> restore bootcmd=run storeboot via jmsc200a-env (both CRC copies)
D=${1:-/data/local/tmp/jmsd200a}
MODE=${2:-dmesg}
ENVTOOL=$D/jmsc200a-env
BN=/dev/block/by-name
set -eu

[ "$(id -u)" = 0 ] || { echo "Must run as root" >&2; exit 1; }
SLOT=$(getprop ro.boot.slot_suffix)
case "$SLOT" in
_b) TARGET=boot_a ;;
_a) TARGET=boot_b ;;
*) echo "Unexpected ro.boot.slot_suffix=$SLOT" >&2; exit 1 ;;
esac

case "$MODE" in
dmesg)
	echo "=== CRUMB ($TARGET +60 MiB) ==="
	dd if="$BN/$TARGET" bs=512 skip=122880 count=1 2>/dev/null | tr -d '\000'
	echo ""
	echo "=== DMESG-ML ($TARGET +56 MiB, tail 80 lines) ==="
	dd if="$BN/$TARGET" bs=1048576 skip=56 count=1 2>/dev/null | tr -d '\000' | tail -n 80
	;;
reset)
	[ -x "$ENVTOOL" ] || { echo "Missing $ENVTOOL" >&2; exit 1; }
	"$ENVTOOL" set "$BN/env" bootcmd "run storeboot"
	"$ENVTOOL" check "$BN/env"
	echo "RESET_BOOTCMD_OK"
	;;
*)
	echo "Usage: sh $0 DIR dmesg|reset" >&2
	exit 2
	;;
esac
