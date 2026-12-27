#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Populate an ext4 USB partition (LABEL=jmsd-root) with Debian 13 (beta3)
# and all live-verified JMSD200A configs (HDMI audio, PipeWire, DPMS-off Xorg,
# real-RPMB tee-supplicant, VDEC unit, slot-aware vendorfw, rtw88 fix).
#
# Never formats a disk automatically; refuses non-USB or wrong-label targets.
# Example:
#   sudo mkfs.ext4 -L jmsd-root /dev/sda1
#   sudo bash scripts/02_populate_usb.sh \
#     --dev /dev/sda1 --artifacts ./out --fw-dir /path/to/unit-fw --user aatif
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "Run with sudo: sudo bash $0 ..." >&2; exit 1; }

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOTFS_OVR="$REPO_DIR/rootfs"
DEV=""
ARTIFACTS="./out"
FW_DIR=""
WANT_LABEL="jmsd-root"
UNAME="debian"
PASS=""
STATIC_IP="192.168.10.2/24"
HOSTNAME_STR="jmsd200a"
MNT="/mnt/jmsd-root"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dev) DEV="$2"; shift 2 ;;
        --artifacts) ARTIFACTS="$2"; shift 2 ;;
        --fw-dir) FW_DIR="$2"; shift 2 ;;
        --label) WANT_LABEL="$2"; shift 2 ;;
        --user) UNAME="$2"; shift 2 ;;
        --password) PASS="$2"; shift 2 ;;
        --static-ip) STATIC_IP="$2"; shift 2 ;;
        --hostname) HOSTNAME_STR="$2"; shift 2 ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

[ -b "$DEV" ] || { echo "ABORT: provide --dev <ext4 usb partition>" >&2; exit 1; }
[ -f "$ARTIFACTS/main-rootfs.tar.gz" ] || { echo "ABORT: missing $ARTIFACTS/main-rootfs.tar.gz" >&2; exit 1; }
[ -f "$ARTIFACTS/tee-supplicant" ] || { echo "ABORT: missing $ARTIFACTS/tee-supplicant" >&2; exit 1; }
MOD_TAR="$(find "$ARTIFACTS" -maxdepth 1 -name 'modules-*.tar.gz' | head -n 1)"
[ -n "$MOD_TAR" ] || { echo "ABORT: missing modules-*.tar.gz in $ARTIFACTS" >&2; exit 1; }

if [ -z "$PASS" ]; then
    read -r -s -p "Password for new user '$UNAME': " PASS; echo
    [ -n "$PASS" ] || { echo "ABORT: empty password" >&2; exit 1; }
fi

PARENT_DISK="/dev/$(lsblk -no PKNAME "$DEV")"
GOT_TRAN="$(lsblk -no TRAN "$PARENT_DISK")"
GOT_FS="$(lsblk -no FSTYPE "$DEV")"
GOT_LABEL="$(lsblk -no LABEL "$DEV")"
GOT_UUID="$(lsblk -no UUID "$DEV")"

echo "Target: $DEV (disk=$PARENT_DISK tran=$GOT_TRAN fs=$GOT_FS label=$GOT_LABEL uuid=$GOT_UUID)"
[ "$GOT_TRAN" = "usb" ] || { echo "ABORT: $PARENT_DISK is not USB (tran=$GOT_TRAN)!" >&2; exit 1; }
[ "$GOT_FS" = "ext4" ] || { echo "ABORT: $DEV is not ext4 (fs=$GOT_FS)!" >&2; exit 1; }
[ "$GOT_LABEL" = "$WANT_LABEL" ] || { echo "ABORT: label '$GOT_LABEL' != '$WANT_LABEL'" >&2; exit 1; }

mkdir -p "$MNT"
cleanup() { sync; umount "$MNT" 2>/dev/null || true; }
trap cleanup EXIT

mount -t ext4 -o rw,noatime "$DEV" "$MNT"
echo "Extracting main-rootfs.tar.gz ..."
tar --numeric-owner -xpf "$ARTIFACTS/main-rootfs.tar.gz" -C "$MNT"

echo "Extracting $(basename "$MOD_TAR") ..."
mkdir -p "$MNT/lib/modules"
tar --numeric-owner -xzf "$MOD_TAR" -C "$MNT/lib/modules"

if [ -n "$FW_DIR" ] && [ -d "$FW_DIR" ]; then
    echo "Installing unit-supplied wireless firmware ..."
    mkdir -p "$MNT/lib/firmware/rtw88" "$MNT/lib/firmware/rtl_bt"
    for f in rtw8822c_fw.bin rtw8822c_wow_fw.bin; do
        [ -f "$FW_DIR/rtw88/$f" ] && install -m 644 "$FW_DIR/rtw88/$f" "$MNT/lib/firmware/rtw88/$f"
    done
    for f in rtl8822cs_fw.bin rtl8822cs_config.bin; do
        [ -f "$FW_DIR/rtl_bt/$f" ] && install -m 644 "$FW_DIR/rtl_bt/$f" "$MNT/lib/firmware/rtl_bt/$f"
    done
else
    echo "NOTE: --fw-dir not provided; copy your box's own rtw8822c_* and rtl8822cs_* firmware later."
fi

# USB-only fstab (Android userdata stays untouched)
cat > "$MNT/etc/fstab" <<FSTAB
UUID=$GOT_UUID / ext4 defaults,noatime 0 1
FSTAB

echo "$HOSTNAME_STR" > "$MNT/etc/hostname"
cat > "$MNT/etc/hosts" <<HOSTS
127.0.0.1 localhost
127.0.1.1 $HOSTNAME_STR
::1 localhost ip6-localhost ip6-loopback
HOSTS

# Static wired IP without default gateway (Wi-Fi internet takes priority)
mkdir -p "$MNT/etc/NetworkManager/system-connections"
cat > "$MNT/etc/NetworkManager/system-connections/wired-static.nmconnection" <<NM
[connection]
id=Wired-Static
uuid=d4b5e9c1-7a32-4f88-9b21-192168010002
type=ethernet
autoconnect=true
autoconnect-priority=100

[ipv4]
method=manual
address1=$STATIC_IP
never-default=true

[ipv6]
method=auto
NM
chmod 600 "$MNT/etc/NetworkManager/system-connections/wired-static.nmconnection"
chown root:root "$MNT/etc/NetworkManager/system-connections/wired-static.nmconnection"

# Disable eMMC-specific services & hardware watchdog
rm -f "$MNT/etc/systemd/system/timers.target.wants/jmsc200a-boot-ok.timer"
rm -f "$MNT/etc/apt/apt.conf.d/95jmsc200a-snapshot"
rm -f "$MNT/etc/systemd/system.conf.d/watchdog.conf"
rm -f "$MNT/etc/systemd/system/network-online.target.wants/NetworkManager-wait-online.service"
date -u > "$MNT/etc/jmsd200a-usb-root"

# Install verified JMSD200A configs (HDMI audio, PipeWire, Xorg DPMS-off, rtw88, OP-TEE/VDEC)
install -D -m 755 "$ROOTFS_OVR/jmsd200a-audio.sh" "$MNT/usr/local/sbin/jmsc200a-audio"
install -D -m 644 "$ROOTFS_OVR/jmsd200a-audio.service" "$MNT/etc/systemd/system/jmsd200a-audio.service"
install -D -m 644 "$ROOTFS_OVR/91-jmsd200a-audio.rules" "$MNT/etc/udev/rules.d/91-jmsd200a-audio.rules"
install -D -m 644 "$ROOTFS_OVR/axg-sound-card.conf" "$MNT/usr/share/alsa/cards/axg-sound-card.conf"
install -D -m 644 "$ROOTFS_OVR/51-jmsd200a-bluetooth.conf" "$MNT/etc/wireplumber/wireplumber.conf.d/51-jmsd200a-bluetooth.conf"
install -D -m 644 "$ROOTFS_OVR/52-jmsd200a-hdmi-passthrough.conf" "$MNT/etc/wireplumber/wireplumber.conf.d/52-jmsd200a-hdmi-passthrough.conf"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-cpufreq.conf" "$MNT/etc/tmpfiles.d/jmsc200a-cpufreq.conf"
install -D -m 755 "$ROOTFS_OVR/jmsd200a-led.sh" "$MNT/usr/local/sbin/jmsd200a-led"
install -D -m 755 "$ROOTFS_OVR/jmsd200a-led.sh" "$MNT/usr/lib/systemd/system-shutdown/jmsd200a-led"
install -D -m 644 "$ROOTFS_OVR/90-jmsd200a-led.rules" "$MNT/etc/udev/rules.d/90-jmsd200a-led.rules"
install -D -m 644 "$ROOTFS_OVR/10-meson.conf" "$MNT/etc/X11/xorg.conf.d/10-meson.conf"
install -D -m 644 "$ROOTFS_OVR/rtw88.conf" "$MNT/etc/modprobe.d/rtw88.conf"

install -D -m 755 "$ARTIFACTS/tee-supplicant" "$MNT/usr/local/sbin/tee-supplicant"
[ -f "$ARTIFACTS/optee-client-LICENSE" ] && install -D -m 644 "$ARTIFACTS/optee-client-LICENSE" "$MNT/usr/local/share/doc/optee-client/LICENSE"
install -D -m 755 "$ROOTFS_OVR/jmsd200a-vendorfw.py" "$MNT/usr/local/sbin/jmsd200a-vendorfw"
install -D -m 644 "$ROOTFS_OVR/61-jmsc200a-tee.rules" "$MNT/etc/udev/rules.d/61-jmsc200a-tee.rules"
install -D -m 644 "$ROOTFS_OVR/tee-supplicant.service" "$MNT/etc/systemd/system/tee-supplicant.service"
install -D -m 644 "$ROOTFS_OVR/50-jmsc200a-tee-supplicant.conf" "$MNT/etc/systemd/system/tee-supplicant.service.d/50-jmsc200a.conf"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-vdec.conf" "$MNT/etc/modprobe.d/jmsc200a-vdec.conf"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-vdec.service" "$MNT/etc/systemd/system/jmsc200a-vdec.service"

mkdir -p "$MNT/etc/systemd/system/multi-user.target.wants"
ln -sf /etc/systemd/system/jmsd200a-audio.service "$MNT/etc/systemd/system/multi-user.target.wants/jmsd200a-audio.service"
ln -sf /etc/systemd/system/tee-supplicant.service "$MNT/etc/systemd/system/multi-user.target.wants/tee-supplicant.service"
ln -sf /etc/systemd/system/jmsc200a-vdec.service "$MNT/etc/systemd/system/multi-user.target.wants/jmsc200a-vdec.service"

# Provision user account
HASH="$(openssl passwd -6 "$PASS")"
if ! grep -q "^${UNAME}:" "$MNT/etc/passwd"; then
    echo "${UNAME}:x:1000:1000:${UNAME}:/home/${UNAME}:/bin/bash" >> "$MNT/etc/passwd"
    echo "${UNAME}:x:1000:" >> "$MNT/etc/group"
    echo "${UNAME}:${HASH}:20796:0:99999:7:::" >> "$MNT/etc/shadow"
    echo "${UNAME}:!::" >> "$MNT/etc/gshadow"
fi
for g in sudo audio video render input plugdev netdev dialout bluetooth; do
    grep -q "^${g}:" "$MNT/etc/group" || continue
    awk -F: -v OFS=: -v g="$g" -v u="$UNAME" \
        '$1 == g { if ($4 == "") $4 = u; else if (index("," $4 ",", "," u ",") == 0) $4 = $4 "," u } { print }' \
        "$MNT/etc/group" > "$MNT/etc/group.tmp" && mv "$MNT/etc/group.tmp" "$MNT/etc/group"
done
mkdir -p "$MNT/home/${UNAME}"
[ -d "$MNT/etc/skel" ] && cp -a "$MNT/etc/skel/." "$MNT/home/${UNAME}/" 2>/dev/null || true
chown -R 1000:1000 "$MNT/home/${UNAME}"
chmod 755 "$MNT/home/${UNAME}"
chmod 640 "$MNT/etc/shadow" "$MNT/etc/gshadow"

# Copy post-boot setup script into the user's home for convenience
install -m 755 "$REPO_DIR/scripts/05_setup_desktop_and_vdec.sh" "$MNT/home/${UNAME}/setup_desktop_and_vdec.sh"
chown 1000:1000 "$MNT/home/${UNAME}/setup_desktop_and_vdec.sh"

df -h "$MNT"
sync
echo ""
echo "USB ROOTFS READY (UUID=$GOT_UUID) — safe to unplug!"
echo "Pass --uuid $GOT_UUID to scripts/04_boot_usb_oneshot.py."
