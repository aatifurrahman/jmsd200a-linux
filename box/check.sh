#!/system/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Read-only pre-flight check for JioSTB JMSD200A (runs as root in Android).
# Checks model, unlock state, slot consistency, rescue image, env CRCs,
# load addresses, RTL8822CS SDIO chip/firmware, and /data free space.
D=${1:-/data/local/tmp/jmsd200a}
ENVTOOL=$D/jmsc200a-env
BN=/dev/block/by-name
fails=0

say() { echo "$1 $2"; [ "$1" = FAIL ] && fails=$((fails + 1)); return 0; }

# 1. root
[ "$(id -u)" = 0 ] && say PASS "root: uid 0" || say FAIL "root: not running as root (uid $(id -u))"

# 2. model
m=$(getprop ro.product.model)
case "$m" in
JMSD200A*) say PASS "model: $m" ;;
*) say WARN "model: '$m' (expected JMSD200A — verify DTB compatibility before flashing)" ;;
esac
say INFO "device: $(getprop ro.product.device), hardware id: $(getprop ro.boot.hardwareid)"
say INFO "bootloader: $(getprop ro.boot.bootloader), fingerprint: $(getprop ro.build.fingerprint)"

# 3. unlocked bootloader
v=$(getprop ro.boot.verifiedbootstate)
[ "$v" = orange ] && say PASS "verified boot state: orange (unlocked)" \
	|| say FAIL "verified boot state: '$v' (must be orange = unlocked)"

# 4. slot cross-check
. "$D/slot.sh" || exit 1
if [ -x "$ENVTOOL" ] && detect_slot "$ENVTOOL"; then
	say PASS "active slot: $ACTIVE; inactive Linux target: $BOOT"
else
	say FAIL "unknown or inconsistent active slot, boot partitions, or env"
fi

# 5. rescue image check (recommended safety net for active Android slot)
RESCUE="/cache/rescue${ACTIVE:-_b}.img"
if [ -f "$RESCUE" ]; then
	say PASS "rescue image: $RESCUE ($(stat -c %s "$RESCUE" 2>/dev/null || echo ?) bytes)"
else
	say WARN "rescue image: $RESCUE not found (recommended before modifying boot or env)"
fi

# 6. partitions and sizes
part() {
	if [ ! -e "$BN/$1" ]; then say FAIL "partition $1: missing"; return; fi
	sz=$(blockdev --getsize64 "$BN/$1" 2>/dev/null)
	if [ -z "$2" ]; then say INFO "partition $1: $sz bytes"
	elif [ "$sz" = "$2" ]; then say PASS "partition $1: $sz bytes"
	else say FAIL "partition $1: $sz bytes (expected $2)"; fi
}
part env 8388608
part boot_a 67108864
part boot_b 67108864
part cache 1610612736
part userdata ""
if [ -n "${BOOT:-}" ] && ML=$(mk_blkdevparts); then
	say PASS "partition table: $(echo "$ML" | tr ',' '\n' | wc -l) partitions readable (Option B RO=1)"
else
	say FAIL "partition table: cannot build blkdevparts="
fi

# 7. U-Boot env CRC, lock state, and load addresses
if [ -x "$ENVTOOL" ]; then
	out=$("$ENVTOOL" check "$BN/env" 2>&1); rc=$?
	echo "$out" | grep -v '^bootcmd' | sed 's/^/    /'
	[ $rc = 0 ] && say PASS "env check: SAFE" || say FAIL "env check: NOT SAFE"
	for a in loadaddr_kernel=0x3080000 dtb_mem_addr=0x1000000; do
		n=${a%%=*}; want=${a#*=}; have=$("$ENVTOOL" get "$BN/env" "$n" 2>/dev/null)
		[ "$have" = "$want" ] && say PASS "env $n=$have" || say FAIL "env $n='$have' (expected $want)"
	done
else
	say FAIL "jmsc200a-env missing at $ENVTOOL"
fi

# 8. SDIO Wi-Fi chip (JMSD200A ships RTL8822CS 024c:c822)
chip=""
for d in /sys/bus/sdio/devices/*; do
	[ -r "$d/vendor" ] || continue
	id="$(sed 's/^0x//' "$d/vendor"):$(sed 's/^0x//' "$d/device")"
	case "$id" in *:*) chip="$chip $id" ;; esac
done
case "$chip" in
*024c:c822*) say PASS "Wi-Fi chip: RTL8822CS (024c:c822)" ;;
"") say WARN "Wi-Fi chip: none visible on SDIO" ;;
*) say WARN "Wi-Fi chip:$chip (expected 024c:c822 RTL8822CS)" ;;
esac

# 9. BT firmware sources on unit
bt=""
for f in /vendor/firmware/rtl8822cs_fw /vendor/firmware/rtl8822cs_config; do
	[ -f "$f" ] && bt="$bt $(basename "$f")"
done
[ -n "$bt" ] && say PASS "BT firmware source:$bt" || say WARN "BT firmware source: rtl8822cs_* not found in /vendor/firmware"

# 10. free space on /data for optional backup staging
dk=$(df -k /data 2>/dev/null | awk 'NR==2 {print $4}')
case "$dk" in
''|*[!0-9]*) say WARN "free space on /data: unknown" ;;
*)
	if [ "$dk" -ge 3145728 ]; then
		say PASS "free space on /data: $((dk / 1024)) MiB"
	else
		say WARN "free space on /data: $((dk / 1024)) MiB (need >= 3072 MiB for full backup incl. super)"
	fi ;;
esac

if [ "$fails" = 0 ]; then
	echo "RESULT: PASS"
else
	echo "RESULT: FAIL ($fails failure(s))"
	exit 1
fi
