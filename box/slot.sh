#!/system/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Shared slot detection and Option B safe blkdevparts= generator for JMSD200A.
detect_slot() {
	ACTIVE=$(getprop ro.boot.slot_suffix)
	BOOT=$("$1" inactive "$BN/env") || return 1
	case "$ACTIVE:$BOOT" in
	_a:boot_b|_b:boot_a) ;;
	*) return 1 ;;
	esac
	a=$(stat -Lc '%t:%T' "$BN/boot_a") || return 1
	b=$(stat -Lc '%t:%T' "$BN/boot_b") || return 1
	[ -b "$BN/boot_a" ] && [ -b "$BN/boot_b" ] && [ "$a" != "$b" ] &&
		[ "$(blockdev --getsize64 "$BN/boot_a")" = 67108864 ] &&
		[ "$(blockdev --getsize64 "$BN/boot_b")" = 67108864 ]
}

# Option B dual-boot: ONLY the inactive Linux boot slot ($BOOT) is writable
# (for DMESG-ML logs at +56 MiB). Every Android partition stays RO=1.
mk_blkdevparts() {
	out=""; cnt=0
	for line in $(for d in /sys/block/mmcblk0/*/partition; do
			p=${d%/partition}; echo "$(cat "$d"):${p##*/}:$(cat "$p/start"):$(cat "$p/size")"
		done | sort -n -t: -k1,1); do
		IFS=: read -r num name st sz <<EOF
$line
EOF
		cnt=$((cnt + 1))
		[ "$num" = "$cnt" ] || return 1
		case "$name" in
		boot_a|boot_b)
			[ "$sz" = 131072 ] && [ $((st % 2)) = 0 ] || return 1
			;;
		esac
		if [ "$name" = "$BOOT" ]; then ro=""; else ro="ro"; fi
		out="$out${out:+,}$((sz / 2))K@$((st / 2))K($name)$ro"
	done
	for need in "(cache)ro" "(env)ro" "(boot_a)" "(boot_b)" "(userdata)ro"; do
		case "$out" in *"$need"*) ;; *) return 1 ;; esac
	done
	echo "blkdevparts=mmcblk0:$out"
}
