#!/system/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Double-SHA-256-verified backup of every partition except userdata (plus
# mmcblk0boot0, mmcblk0boot1, first 8 MiB of mmcblk0, and unit BT firmware).
# Usage: sh backup.sh DIR [--skip-super]
D=${1:-/data/local/tmp/jmsd200a}
SKIP_SUPER=0
[ "${2:-}" = "--skip-super" ] && SKIP_SUPER=1
B=$D/backup
BN=/dev/block/by-name
set -u
rm -rf "$B"; mkdir -p "$B/firmware" || exit 2
: > "$B/SHA256SUMS"
bad=0

save() { # src name [count_in_MiB]
	src=$1; out=$B/$2.img
	if [ -n "${3:-}" ]; then
		dd if="$src" of="$out" bs=1048576 count="$3" 2>/dev/null
		h1=$(dd if="$src" bs=1048576 count="$3" 2>/dev/null | sha256sum | cut -d' ' -f1)
	else
		dd if="$src" of="$out" bs=1048576 2>/dev/null
		h1=$(sha256sum < "$src" | cut -d' ' -f1)
	fi
	h2=$(sha256sum < "$out" | cut -d' ' -f1)
	if [ "$h1" = "$h2" ]; then
		echo "$h2  $2.img" >> "$B/SHA256SUMS"
		echo "ok   $2 ($(stat -c %s "$out") bytes)"
	else
		echo "BAD  $2: device and copy differ"
		bad=$((bad + 1))
	fi
}

for p in $(ls "$BN"); do
	case "$p" in
	userdata|mmcblk0|mmcblk0boot0|mmcblk0boot1) continue ;;
	super) [ "$SKIP_SUPER" = 1 ] && continue ;;
	esac
	save "$BN/$p" "$p"
done
save /dev/block/mmcblk0boot0 mmcblk0boot0
save /dev/block/mmcblk0boot1 mmcblk0boot1
save /dev/block/mmcblk0 mmcblk0-first8M 8

for f in /vendor/firmware/rtl8822cs_fw /vendor/firmware/rtl8822cs_config; do
	[ -f "$f" ] && cp "$f" "$B/firmware/" && echo "fw   $(basename "$f")"
done

getprop > "$B/getprop.txt"
cat /proc/partitions > "$B/partitions.txt"
chmod -R a+rX "$B"
if [ "$bad" = 0 ]; then
	echo "BACKUP OK: $(wc -l < "$B/SHA256SUMS") images"
else
	echo "BACKUP FAILED: $bad"
	exit 1
fi
