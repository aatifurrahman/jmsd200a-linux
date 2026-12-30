#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build a ready-to-flash Debian 13 (beta3) ext4 rootfs image for JioSTB JMSD200A
# on an x86_64 host via QEMU user emulation + chroot (dramatically faster than
# running apt on a USB flash drive).
#
# Prerequisites (Ubuntu 26.04):
#   sudo apt install qemu-user qemu-user-binfmt e2fsprogs openssl
#
# Example (clean reusable desktop image + Mesa 26.x from trixie-backports):
#   sudo bash scripts/02b_build_image_chroot.sh \
#     --artifacts ./out --out ./out/jmsd-root-b3.img \
#     --size 5G --user aatif --de lxqt --browser --mesa-backports --autologin \
#     --bt-fw-dir /path/to/unit-backup/firmware
#
# Wi-Fi firmware (rtw8822c_fw.bin + rtw8822c_wow_fw.bin) is auto-copied from
# --fw-dir/rtw88/ or decompressed from host /lib/firmware/rtw88/*.bin.zst.
# BT firmware (rtl8822cs_fw[.bin] + rtl8822cs_config[.bin]) is read from
# --bt-fw-dir or --fw-dir/rtl_bt/. Pass --no-host-rtw88 for a firmware-free image.
#
# Then write to USB in ONE sequential pass:
#   sudo dd if=out/jmsd-root-b3.img of=/dev/sdX1 bs=4M conv=fsync status=progress
#   sudo resize2fs /dev/sdX1
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "Run with sudo: sudo bash $0 ..." >&2; exit 1; }

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOTFS_OVR="$REPO_DIR/rootfs"
ARTIFACTS="./out"
OUT_IMG="./out/jmsd-root-b3.img"
IMG_SIZE="4G"
LABEL="jmsd-root"
HOSTNAME_STR="jmsd200a"
UNAME="aatif"
PASS=""
STATIC_IP=""
DE="lxqt"
INSTALL_BROWSER=false
MESA_BACKPORTS=false
AUTOLOGIN=false
FW_DIR=""
BT_FW_DIR=""
EXTRA_DEBS_DIR=""
WITH_BT_AAC=false
USE_HOST_RTW88=true

while [[ $# -gt 0 ]]; do
    case "$1" in
        --artifacts) ARTIFACTS="$2"; shift 2 ;;
        --out) OUT_IMG="$2"; shift 2 ;;
        --size) IMG_SIZE="$2"; shift 2 ;;
        --label) LABEL="$2"; shift 2 ;;
        --hostname) HOSTNAME_STR="$2"; shift 2 ;;
        --user) UNAME="$2"; shift 2 ;;
        --password) PASS="$2"; shift 2 ;;
        --static-ip) STATIC_IP="$2"; shift 2 ;;
        --de) DE="$2"; shift 2 ;;
        --browser) INSTALL_BROWSER=true; shift ;;
        --mesa-backports) MESA_BACKPORTS=true; shift ;;
        --autologin) AUTOLOGIN=true; shift ;;
        --fw-dir) FW_DIR="$2"; shift 2 ;;
        --bt-fw-dir) BT_FW_DIR="$2"; shift 2 ;;
        --extra-debs) EXTRA_DEBS_DIR="$2"; shift 2 ;;
        --with-bt-aac) WITH_BT_AAC=true; shift ;;
        --no-host-rtw88) USE_HOST_RTW88=false; shift ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

case "$DE" in
    lxqt|xfce|none) ;;
    *) echo "Supported --de values: lxqt, xfce, none" >&2; exit 2 ;;
esac

[ -f "$ARTIFACTS/main-rootfs.tar.gz" ] || { echo "Missing $ARTIFACTS/main-rootfs.tar.gz (run scripts/01_build_artifacts.py)" >&2; exit 1; }
[ -f "$ARTIFACTS/tee-supplicant" ] || { echo "Missing $ARTIFACTS/tee-supplicant" >&2; exit 1; }
MOD_TAR="$(find "$ARTIFACTS" -maxdepth 1 -name 'modules-*.tar.gz' | head -n 1)"
[ -n "$MOD_TAR" ] || { echo "Missing modules-*.tar.gz in $ARTIFACTS" >&2; exit 1; }

# Verify QEMU aarch64 user emulation + binfmt_misc
QEMU_BIN="$(command -v qemu-aarch64-static || command -v qemu-aarch64 || true)"
[ -n "$QEMU_BIN" ] || { echo "Missing qemu-aarch64 (Ubuntu 26.04: sudo apt install qemu-user qemu-user-binfmt)" >&2; exit 1; }
BM_ENTRY="/proc/sys/fs/binfmt_misc/qemu-aarch64"
[ -f "$BM_ENTRY" ] || { echo "binfmt_misc entry $BM_ENTRY missing (install qemu-user-binfmt)" >&2; exit 1; }
NEED_QEMU_COPY=false
if ! grep -q '^flags:.*F' "$BM_ENTRY" 2>/dev/null; then
    NEED_QEMU_COPY=true
fi

if [ -z "$PASS" ]; then
    read -r -s -p "Password for user '$UNAME': " PASS; echo
    [ -n "$PASS" ] || { echo "ABORT: empty password" >&2; exit 1; }
fi

mkdir -p "$(dirname "$OUT_IMG")"
rm -f "$OUT_IMG" "$OUT_IMG.uuid" "$OUT_IMG.sha256"
echo "== [1/6] Creating sparse $IMG_SIZE ext4 image: $OUT_IMG =="
truncate -s "$IMG_SIZE" "$OUT_IMG"
mkfs.ext4 -F -q -L "$LABEL" "$OUT_IMG"
IMG_UUID="$(blkid -s UUID -o value "$OUT_IMG")"
echo "Image UUID=$IMG_UUID LABEL=$LABEL"

MNT="$(mktemp -d /tmp/jmsd_img_mnt.XXXXXX)"
COPIED_QEMU=""
cleanup() {
    set +e
    [ -n "$COPIED_QEMU" ] && rm -f "$COPIED_QEMU"
    rm -f "$MNT/usr/sbin/policy-rc.d"
    if [ -f "$MNT/etc/resolv.conf.jmsd-bak" ] || [ -L "$MNT/etc/resolv.conf.jmsd-bak" ]; then
        rm -f "$MNT/etc/resolv.conf"
        mv "$MNT/etc/resolv.conf.jmsd-bak" "$MNT/etc/resolv.conf"
    fi
    for sub in dev/pts dev proc sys run; do
        mountpoint -q "$MNT/$sub" && umount -l "$MNT/$sub"
    done
    mountpoint -q "$MNT" && umount "$MNT"
    rmdir "$MNT" 2>/dev/null || true
}
trap cleanup EXIT

mount -o loop,rw,noatime "$OUT_IMG" "$MNT"

echo "== [2/6] Extracting Debian 13 rootfs + beta3 kernel modules =="
tar --numeric-owner -xpf "$ARTIFACTS/main-rootfs.tar.gz" -C "$MNT"
mkdir -p "$MNT/lib/modules"
tar --numeric-owner -xzf "$MOD_TAR" -C "$MNT/lib/modules"

# Wireless firmware: Wi-Fi from --fw-dir/rtw88/ or host /lib/firmware/rtw88/*.zst;
# BT from --bt-fw-dir or --fw-dir/rtl_bt/ (accepts both *.bin and raw backup names).
mkdir -p "$MNT/lib/firmware/rtw88" "$MNT/lib/firmware/rtl_bt"
for f in rtw8822c_fw.bin rtw8822c_wow_fw.bin; do
    if [ -n "$FW_DIR" ] && [ -f "$FW_DIR/rtw88/$f" ]; then
        install -m 644 "$FW_DIR/rtw88/$f" "$MNT/lib/firmware/rtw88/$f"
        echo "  Wi-Fi FW: $FW_DIR/rtw88/$f"
    elif [ -n "$FW_DIR" ] && [ -f "$FW_DIR/$f" ]; then
        install -m 644 "$FW_DIR/$f" "$MNT/lib/firmware/rtw88/$f"
        echo "  Wi-Fi FW: $FW_DIR/$f"
    elif [ "$USE_HOST_RTW88" = true ] && [ -f "/lib/firmware/rtw88/$f" ]; then
        install -m 644 "/lib/firmware/rtw88/$f" "$MNT/lib/firmware/rtw88/$f"
        echo "  Wi-Fi FW: /lib/firmware/rtw88/$f"
    elif [ "$USE_HOST_RTW88" = true ] && [ -f "/lib/firmware/rtw88/$f.zst" ] && command -v zstd >/dev/null; then
        zstd -d -f -q -o "$MNT/lib/firmware/rtw88/$f" "/lib/firmware/rtw88/$f.zst"
        chmod 644 "$MNT/lib/firmware/rtw88/$f"
        echo "  Wi-Fi FW: /lib/firmware/rtw88/$f.zst (decompressed)"
    fi
done

copy_bt_fw() {
    local dst="$1"
    shift
    for cand in "$@"; do
        if [ -f "$cand" ]; then
            install -m 644 "$cand" "$MNT/lib/firmware/rtl_bt/$dst"
            echo "  BT FW   : $cand -> rtl_bt/$dst"
            return 0
        fi
    done
    return 1
}
BT_SEARCH=()
[ -n "$BT_FW_DIR" ] && BT_SEARCH+=("$BT_FW_DIR")
[ -n "$FW_DIR" ] && BT_SEARCH+=("$FW_DIR/rtl_bt" "$FW_DIR")
if [ "${#BT_SEARCH[@]}" -gt 0 ]; then
    copy_bt_fw "rtl8822cs_fw.bin" "${BT_SEARCH[@]/%//rtl8822cs_fw.bin}" "${BT_SEARCH[@]/%//rtl8822cs_fw}" || \
        echo "  WARN: rtl8822cs_fw not found in: ${BT_SEARCH[*]}"
    copy_bt_fw "rtl8822cs_config.bin" "${BT_SEARCH[@]/%//rtl8822cs_config.bin}" "${BT_SEARCH[@]/%//rtl8822cs_config}" || \
        echo "  WARN: rtl8822cs_config not found in: ${BT_SEARCH[*]}"
fi

echo "== [3/6] Installing JMSD200A configs (audio, BT, LED, cpufreq, DPMS-off, OP-TEE/VDEC) =="
cat > "$MNT/etc/fstab" <<FSTAB
UUID=$IMG_UUID / ext4 defaults,noatime 0 1
FSTAB
echo "$HOSTNAME_STR" > "$MNT/etc/hostname"
cat > "$MNT/etc/hosts" <<HOSTS
127.0.0.1 localhost
127.0.1.1 $HOSTNAME_STR
::1 localhost ip6-localhost ip6-loopback
HOSTS

if [ -n "$STATIC_IP" ]; then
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
fi

# Disable eMMC-only services & hardware watchdog
rm -f "$MNT/etc/systemd/system/timers.target.wants/jmsc200a-boot-ok.timer"
rm -f "$MNT/etc/apt/apt.conf.d/95jmsc200a-snapshot"
rm -f "$MNT/etc/systemd/system.conf.d/watchdog.conf"
rm -f "$MNT/etc/systemd/system/network-online.target.wants/NetworkManager-wait-online.service"
date -u > "$MNT/etc/jmsd200a-usb-root"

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
install -D -m 644 "$ROOTFS_OVR/blacklist-ao-cec-g12a.conf" "$MNT/etc/modprobe.d/blacklist-ao-cec-g12a.conf"
install -D -m 644 "$ROOTFS_OVR/jmsd200a-cec.conf" "$MNT/etc/modules-load.d/jmsd200a-cec.conf"
if [ -f "$ARTIFACTS/ao-cec-g12a-sc2.ko" ]; then
    KVER="$(basename "$MOD_TAR" .tar.gz | sed 's/^modules-//')"
    echo "Installing SC2 HDMI-CEC module: ao-cec-g12a-sc2.ko (kver=$KVER)"
    install -D -m 644 "$ARTIFACTS/ao-cec-g12a-sc2.ko" "$MNT/lib/modules/$KVER/extra/ao-cec-g12a-sc2.ko"
fi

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

# Media / VA-API env files & beta3 helper overlays
install -D -m 644 "$ROOTFS_OVR/50-jmsc200a-vaapi.conf" "$MNT/etc/environment.d/50-jmsc200a-vaapi.conf"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-vaapi.sh" "$MNT/etc/profile.d/jmsc200a-vaapi.sh"
install -D -m 644 "$ROOTFS_OVR/media/51-jmsc200a-firefox-rdd.conf" "$MNT/etc/environment.d/51-jmsc200a-firefox-rdd.conf"
install -D -m 644 "$ROOTFS_OVR/media/52-jmsc200a-gst-av1.conf" "$MNT/etc/environment.d/52-jmsc200a-gst-av1.conf"
install -D -m 644 "$ROOTFS_OVR/media/jmsc200a-gst-av1.sh" "$MNT/etc/profile.d/jmsc200a-gst-av1.sh"
install -D -m 644 "$ROOTFS_OVR/media/jmsc200a-firefox-policies.json" "$MNT/etc/firefox/policies/policies.json"
install -D -m 644 "$ROOTFS_OVR/media/jmsc200a-firefox-policies.json" "$MNT/etc/firefox-esr/policies/policies.json"
install -D -m 644 "$ROOTFS_OVR/media/MEDIA.txt" "$MNT/usr/local/share/doc/jmsc200a/MEDIA.txt"
install -D -m 644 "$ROOTFS_OVR/desktop/80-jmsc200a-hide-emmc.rules" "$MNT/etc/udev/rules.d/80-jmsc200a-hide-emmc.rules"
install -D -m 644 "$ROOTFS_OVR/85-jmsd200a-usb-hdd-shutdown.rules" "$MNT/etc/udev/rules.d/85-jmsd200a-usb-hdd-shutdown.rules"
install -D -m 644 "$ROOTFS_OVR/input/61-jmsd200a-ble-remote.hwdb" "$MNT/etc/udev/hwdb.d/61-jmsd200a-ble-remote.hwdb"
install -D -m 644 "$ROOTFS_OVR/desktop/50-networkmanager-netdev.rules" "$MNT/etc/polkit-1/rules.d/50-networkmanager-netdev.rules"
install -D -m 755 "$ROOTFS_OVR/desktop/jmsc200a-hdmi-volume-once.sh" "$MNT/usr/local/bin/jmsc200a-hdmi-volume-once"
install -D -m 644 "$ROOTFS_OVR/desktop/jmsc200a-labwc.pref" "$MNT/etc/apt/preferences.d/jmsc200a-labwc"
install -D -m 644 "$ROOTFS_OVR/desktop/zram-generator.conf" "$MNT/etc/systemd/zram-generator.conf"
install -D -m 644 "$ROOTFS_OVR/desktop/90-jmsc200a-zram.conf" "$MNT/etc/sysctl.d/90-jmsc200a-zram.conf"
install -D -m 644 "$ROOTFS_OVR/desktop/jmsc200a-sleep.conf" "$MNT/etc/systemd/sleep.conf.d/50-jmsc200a.conf"
install -D -m 644 "$ROOTFS_OVR/media/kodi-guisettings.xml" "$MNT/etc/skel/.kodi/userdata/guisettings.xml"
install -D -m 755 "$ROOTFS_OVR/jmsc200a-usb-mode.sh" "$MNT/usr/local/sbin/jmsc200a-usb-mode"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-usb-mode.service" "$MNT/etc/systemd/system/jmsc200a-usb-mode.service"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-usb0-nm.conf" "$MNT/etc/NetworkManager/conf.d/50-jmsc200a-usb0.conf"
install -D -m 755 "$ROOTFS_OVR/jmsc200a-debug.sh" "$MNT/usr/local/sbin/jmsc200a-debug"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-debug.service" "$MNT/etc/systemd/system/jmsc200a-debug.service"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-boost.conf.disabled" "$MNT/usr/local/share/jmsc200a/jmsc200a-boost.conf.disabled"
install -D -m 755 "$ROOTFS_OVR/jmsc200a-browser.sh" "$MNT/usr/local/sbin/jmsc200a-browser"
install -D -m 755 "$ROOTFS_OVR/jmsc200a-widevine.sh" "$MNT/usr/local/sbin/jmsc200a-widevine"
install -D -m 755 "$ROOTFS_OVR/jmsc200a-bt-aac.sh" "$MNT/usr/local/sbin/jmsc200a-bt-aac"

VAAPI_DEB="$(find "$ARTIFACTS" -maxdepth 1 -name 'jmsc200a-libva-v4l2-request_*_arm64.deb' | head -n 1)"
if [ -n "$VAAPI_DEB" ]; then
    echo "Staging VA-API driver: $(basename "$VAAPI_DEB")"
    cp "$VAAPI_DEB" "$MNT/tmp/vaapi-driver.deb"
fi

if [ -n "$EXTRA_DEBS_DIR" ]; then
    [ -d "$EXTRA_DEBS_DIR" ] || { echo "Missing --extra-debs dir: $EXTRA_DEBS_DIR" >&2; exit 1; }
    mkdir -p "$MNT/tmp/extra-debs" "$MNT/tmp/extra-debs-nonfree"
    for deb in "$EXTRA_DEBS_DIR"/*.deb; do
        [ -f "$deb" ] || continue
        base="$(basename "$deb")"
        if [[ "$base" == jmsc200a-pipewire-bt-aac_*.deb ]]; then
            if [ "$WITH_BT_AAC" = true ]; then
                echo "Staging extra non-free-dep deb (personal): $base"
                cp "$deb" "$MNT/tmp/extra-debs-nonfree/"
            else
                echo "Skipping $base (non-free libfdk-aac dep; pass --with-bt-aac for personal image)"
            fi
            continue
        fi
        echo "Staging extra deb: $base"
        cp "$deb" "$MNT/tmp/extra-debs/"
    done
fi

if [ "$MESA_BACKPORTS" = true ]; then
    install -D -m 644 "$ROOTFS_OVR/jmsc200a-mesa-backports.pref" "$MNT/etc/apt/preferences.d/jmsc200a-mesa-backports.pref"
    echo "deb http://deb.debian.org/debian trixie-backports main" > "$MNT/etc/apt/sources.list.d/trixie-backports.list"
fi

# Provision user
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
install -m 755 "$REPO_DIR/scripts/05_setup_desktop_and_vdec.sh" "$MNT/home/${UNAME}/setup_desktop_and_vdec.sh"
chown 1000:1000 "$MNT/home/${UNAME}/setup_desktop_and_vdec.sh"

echo "== [4/6] Entering QEMU aarch64 chroot to install packages =="
if [ "$NEED_QEMU_COPY" = true ]; then
    COPIED_QEMU="$MNT/usr/bin/$(basename "$QEMU_BIN")"
    cp "$QEMU_BIN" "$COPIED_QEMU"
    chmod 755 "$COPIED_QEMU"
fi
# Prevent services from starting in chroot
printf '#!/bin/sh\nexit 101\n' > "$MNT/usr/sbin/policy-rc.d"
chmod 755 "$MNT/usr/sbin/policy-rc.d"

# Preserve original resolv.conf and use host DNS during apt
if [ -e "$MNT/etc/resolv.conf" ] || [ -L "$MNT/etc/resolv.conf" ]; then
    mv "$MNT/etc/resolv.conf" "$MNT/etc/resolv.conf.jmsd-bak"
fi
cp -L /etc/resolv.conf "$MNT/etc/resolv.conf"

mount -t proc proc "$MNT/proc"
mount -t sysfs sysfs "$MNT/sys"
mount --bind /dev "$MNT/dev"
mount --bind /dev/pts "$MNT/dev/pts"
mount -t tmpfs tmpfs "$MNT/run"

PKGS=(locales systemd-zram-generator dmsetup v4l-utils ir-keytable curl)
if [ "$DE" != "none" ]; then
    PKGS+=(
        lightdm lightdm-gtk-greeter
        xserver-xorg-core xserver-xorg-input-libinput
        libgl1-mesa-dri mesa-utils dbus-x11
        network-manager-gnome blueman pavucontrol pulseaudio-utils
        rtkit earlyoom udisks2 gvfs
        fonts-dejavu fonts-noto-color-emoji
        pipewire pipewire-pulse pipewire-alsa wireplumber libspa-0.2-bluetooth dbus-user-session
        gstreamer1.0-tools gstreamer1.0-plugins-base gstreamer1.0-plugins-base-apps \
        gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-x gstreamer1.0-gl \
        mpv vainfo
    )
    if [ "$DE" = "lxqt" ]; then
        PKGS+=(openbox lxqt-core lxqt-panel pcmanfm-qt qterminal featherpad papirus-icon-theme qt6-svg-plugins wlr-randr wdisplays)
    else
        PKGS+=(xfce4 xfce4-terminal thunar-volman)
    fi
    [ "$INSTALL_BROWSER" = true ] && PKGS+=(firefox-esr)
fi

cat > "$MNT/tmp/jmsd_chroot_setup.sh" <<CHROOT_EOF
#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
APT_OPTS="-o Acquire::ForceIPv4=true -o Acquire::Retries=5 -o Acquire::http::Timeout=30"
apt-get \$APT_OPTS update
apt-get \$APT_OPTS install -y --no-install-recommends ${PKGS[*]}
if [ "$MESA_BACKPORTS" = "true" ]; then
    apt-get \$APT_OPTS install -y -t trixie-backports libgl1-mesa-dri libegl-mesa0 libglx-mesa0 libgbm1 || true
    dpkg-query -W libegl-mesa0 libgl1-mesa-dri 2>/dev/null || true
fi
if [ -f /tmp/vaapi-driver.deb ]; then
    dpkg -i /tmp/vaapi-driver.deb || apt-get \$APT_OPTS install -y --no-install-recommends -f
    rm -f /tmp/vaapi-driver.deb
fi
if command -v depmod >/dev/null 2>&1; then
    for kd in /lib/modules/*; do
        [ -d "$kd" ] && depmod -a "$(basename "$kd")" || true
    done
fi
if [ -d /tmp/extra-debs ] && ls /tmp/extra-debs/*.deb >/dev/null 2>&1; then
    dpkg -i /tmp/extra-debs/*.deb || apt-get \$APT_OPTS install -y --no-install-recommends -f
    rm -rf /tmp/extra-debs
fi
if [ -d /tmp/extra-debs-nonfree ] && ls /tmp/extra-debs-nonfree/*.deb >/dev/null 2>&1; then
    echo "deb http://deb.debian.org/debian trixie non-free" > /etc/apt/sources.list.d/jmsc200a-tmp-nonfree.list
    apt-get \$APT_OPTS update
    dpkg -i /tmp/extra-debs-nonfree/*.deb || apt-get \$APT_OPTS install -y --no-install-recommends -f
    rm -f /etc/apt/sources.list.d/jmsc200a-tmp-nonfree.list
    rm -rf /tmp/extra-debs-nonfree
fi
rm -rf /tmp/extra-debs /tmp/extra-debs-nonfree
sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
locale-gen en_US.UTF-8
update-locale LANG=en_US.UTF-8
command -v systemd-hwdb >/dev/null 2>&1 && systemd-hwdb update || true
mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/50-jmsd-size.conf <<'JRNL'
[Journal]
SystemMaxUse=50M
JRNL
cat > /etc/default/earlyoom <<'EOOM'
EARLYOOM_ARGS="-r 60 -m 10 -s 10 --avoid '(^|/)(init|systemd|sshd|labwc|Xwayland|lightdm|pipewire|wireplumber)$'"
EOOM
systemctl enable earlyoom 2>/dev/null || true
if [ "$DE" != "none" ]; then
    mkdir -p /etc/lightdm/lightdm.conf.d
    {
        echo "[Seat:*]"
        echo "user-session=$DE"
        if [ "$AUTOLOGIN" = "true" ]; then
            echo "autologin-user=$UNAME"
            echo "autologin-user-timeout=0"
        fi
    } > /etc/lightdm/lightdm.conf.d/50-jmsd.conf
    systemctl enable lightdm
    systemctl set-default graphical.target
    if [ "$DE" = "lxqt" ]; then
        mkdir -p "/home/$UNAME/.config/lxqt" "/home/$UNAME/.config/gtk-3.0"
        cat > "/home/$UNAME/.config/lxqt/lxqt.conf" <<'LXQTC'
[General]
__userfile__=true
icon_theme=Papirus-Dark
LXQTC
        cat > "/home/$UNAME/.config/lxqt/session.conf" <<'LXQTS'
[General]
__userfile__=true
compositor=labwc
window_manager=openbox
LXQTS
        cat > "/home/$UNAME/.config/gtk-3.0/settings.ini" <<'GTKS'
[Settings]
gtk-icon-theme-name=Papirus-Dark
GTKS
        if [ -f /usr/share/lxqt/wallpapers/origami-dark.png ]; then
            mkdir -p "/home/$UNAME/.config/pcmanfm-qt/lxqt"
            cat > "/home/$UNAME/.config/pcmanfm-qt/lxqt/settings.conf" <<'WP'
[Desktop]
BgColor=#000000
Wallpaper=/usr/share/lxqt/wallpapers/origami-dark.png
WallpaperMode=zoom
WP
        fi
    fi
    mkdir -p "/home/$UNAME/.config/mpv"
    cat > "/home/$UNAME/.config/mpv/mpv.conf" <<'MPV'
hwdec=vaapi
vo=gpu
gpu-context=wayland,x11egl,drm
profile=fast
opengl-glfinish=yes
MPV
    chown -R 1000:1000 "/home/$UNAME/.config"
fi
apt-get clean
rm -rf /var/lib/apt/lists/*
CHROOT_EOF
chmod 755 "$MNT/tmp/jmsd_chroot_setup.sh"
chroot "$MNT" /tmp/jmsd_chroot_setup.sh
rm -f "$MNT/tmp/jmsd_chroot_setup.sh"

echo "== [5/6] Unmounting & checking ext4 filesystem =="
df -h "$MNT"
sync
cleanup
trap - EXIT
e2fsck -fy "$OUT_IMG" >/dev/null || true

echo "== [6/6] Writing manifest =="
echo "$IMG_UUID" > "$OUT_IMG.uuid"
sha256sum "$OUT_IMG" > "$OUT_IMG.sha256"
ls -lh "$OUT_IMG" "$OUT_IMG.sha256" "$OUT_IMG.uuid"
echo ""
echo "IMAGE READY!"
echo "  Write once to USB: sudo dd if=$OUT_IMG of=/dev/sdX1 bs=4M conv=fsync status=progress && sudo resize2fs /dev/sdX1"
echo "  Copy unit FW (if omitted): mount USB and place rtw8822c_* + rtl8822cs_* in /lib/firmware/"
echo "  On first boot in Debian, extract VDEC FW RO from vendor_b:"
echo "    sudo /usr/local/sbin/jmsd200a-vendorfw --super /dev/super && sudo systemctl restart jmsc200a-vdec"
echo "  Boot command: python3 scripts/04_boot_usb_oneshot.py --stb-ip <IP> --uuid $IMG_UUID"
