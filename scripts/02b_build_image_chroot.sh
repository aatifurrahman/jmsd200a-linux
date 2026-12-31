#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build a ready-to-flash Debian 13 (trixie) ext4 rootfs image for JioSTB JMSD200A
# on an x86_64 host via QEMU user emulation + chroot.
#
# Supports TWO modes (--desktop-mode auto|prebuilt|full):
#   - prebuilt: when --artifacts/main-rootfs.tar.gz comes from upstream's
#               beta3.1 Desktop ZIP (via scripts/01_build_artifacts.py --desktop),
#               preserves the verified Mesa 26.1.6-1~bpo13+1jmsc1 (Panfrost exit
#               fix), labwc 0.8.3-1jmsc2 (focus fixes), cleaned LXQt Wayland
#               panel/rc.xml, greetd+tuigreet, firmware-realtek (0xb5d66dcb),
#               and Kodi 22/FFmpeg/libva — layering only JMSD200A overrides.
#   - full:     when starting from the minimal server main-rootfs.tar.gz,
#               installs the complete Wayland Desktop package set (matching
#               upstream build-desktop.sh), cleans panel.conf/rc.xml, avoids
#               openbox conflicts on Wayland, and configures greetd (default
#               for lxqt) or lightdm.
#
# Prerequisites (Ubuntu 26.04):
#   sudo apt install qemu-user qemu-user-binfmt e2fsprogs openssl
#
# Example (recommended — beta3.1 Desktop artifacts):
#   python3 scripts/01_build_artifacts.py --desktop --out ./out
#   sudo bash scripts/02b_build_image_chroot.sh \
#     --artifacts ./out --out ./out/jmsd-root-b3.1.img \
#     --size 6G --user aatif --autologin \
#     --bt-fw-dir /path/to/unit-backup/firmware
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "Run with sudo: sudo bash $0 ..." >&2; exit 1; }

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOTFS_OVR="$REPO_DIR/rootfs"
ARTIFACTS="./out"
OUT_IMG="./out/jmsd-root-b3.1.img"
IMG_SIZE="6G"
LABEL="jmsd-root"
HOSTNAME_STR="jmsd200a"
UNAME="aatif"
PASS=""
STATIC_IP=""
TZ_NAME=""
ARCHIVE_UUID=""
DE="lxqt"
DM="auto"
DESKTOP_MODE="auto"
INSTALL_BROWSER=false
MESA_BACKPORTS=false
AUTOLOGIN=false
ENABLE_WEBREMOTE=false
KANSHI_1080P=false
SSH_KEY_FILE=""
FW_DIR=""
BT_FW_DIR=""
USE_OEM_BT_FW=false
INSTALL_REALTEK_FW=false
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
        --tz) TZ_NAME="$2"; shift 2 ;;
        --archive-uuid) ARCHIVE_UUID="$2"; shift 2 ;;
        --de) DE="$2"; shift 2 ;;
        --dm) DM="$2"; shift 2 ;;
        --desktop-mode) DESKTOP_MODE="$2"; shift 2 ;;
        --browser) INSTALL_BROWSER=true; shift ;;
        --mesa-backports) MESA_BACKPORTS=true; shift ;;
        --autologin) AUTOLOGIN=true; shift ;;
        --enable-webremote) ENABLE_WEBREMOTE=true; shift ;;
        --kanshi-1080p) KANSHI_1080P=true; shift ;;
        --ssh-key) SSH_KEY_FILE="$2"; shift 2 ;;
        --fw-dir) FW_DIR="$2"; shift 2 ;;
        --bt-fw-dir) BT_FW_DIR="$2"; shift 2 ;;
        --use-oem-bt-fw) USE_OEM_BT_FW=true; shift ;;
        --realtek-fw) INSTALL_REALTEK_FW=true; shift ;;
        --extra-debs) EXTRA_DEBS_DIR="$2"; shift 2 ;;
        --with-bt-aac) WITH_BT_AAC=true; shift ;;
        --no-host-rtw88) USE_HOST_RTW88=false; shift ;;
        -h|--help) sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

case "$DE" in
    lxqt|xfce|none) ;;
    *) echo "Supported --de values: lxqt, xfce, none" >&2; exit 2 ;;
esac
case "$DM" in
    auto)
        if [ "$DE" = "lxqt" ]; then DM="greetd"; else DM="lightdm"; fi
        ;;
    greetd|lightdm) ;;
    *) echo "Supported --dm values: auto, greetd, lightdm" >&2; exit 2 ;;
esac
case "$DESKTOP_MODE" in
    auto|prebuilt|full) ;;
    *) echo "Supported --desktop-mode values: auto, prebuilt, full" >&2; exit 2 ;;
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

echo "== [2/6] Extracting Debian 13 rootfs + kernel modules =="
tar --numeric-owner -xpf "$ARTIFACTS/main-rootfs.tar.gz" -C "$MNT"
mkdir -p "$MNT/lib/modules"
tar --numeric-owner -xzf "$MOD_TAR" -C "$MNT/lib/modules"

if [ "$DESKTOP_MODE" = "auto" ]; then
    if [ -x "$MNT/usr/bin/labwc" ] && [ -x "$MNT/usr/bin/lxqt-session" ] && [ -x "$MNT/usr/sbin/greetd" ]; then
        DESKTOP_MODE="prebuilt"
    else
        DESKTOP_MODE="full"
    fi
fi
echo "Desktop mode: $DESKTOP_MODE (DE=$DE DM=$DM)"

# Preserve Debian firmware-realtek rtl8822cs_fw.bin (0xb5d66dcb) if present,
# unless --use-oem-bt-fw is passed. Always keep/induct unit rtl8822cs_config.bin.
mkdir -p "$MNT/lib/firmware/rtw88" "$MNT/lib/firmware/rtl_bt"
for f in rtw8822c_fw.bin rtw8822c_wow_fw.bin; do
    if [ -f "$MNT/lib/firmware/rtw88/$f" ] && [ "$USE_OEM_BT_FW" != true ]; then
        echo "  Wi-Fi FW: keeping packaged /lib/firmware/rtw88/$f"
    elif [ -n "$FW_DIR" ] && [ -f "$FW_DIR/rtw88/$f" ]; then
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
    if [ "$USE_OEM_BT_FW" = true ] || [ ! -f "$MNT/lib/firmware/rtl_bt/rtl8822cs_fw.bin" ]; then
        copy_bt_fw "rtl8822cs_fw.bin" "${BT_SEARCH[@]/%//rtl8822cs_fw.bin}" "${BT_SEARCH[@]/%//rtl8822cs_fw}" || \
            echo "  WARN: rtl8822cs_fw not found in: ${BT_SEARCH[*]}"
    else
        echo "  BT FW   : keeping packaged rtl8822cs_fw.bin (Debian 0xb5d66dcb fix for 0509:0113)"
    fi
    copy_bt_fw "rtl8822cs_config.bin" "${BT_SEARCH[@]/%//rtl8822cs_config.bin}" "${BT_SEARCH[@]/%//rtl8822cs_config}" || \
        echo "  WARN: rtl8822cs_config not found in: ${BT_SEARCH[*]}"
    [ -f "$MNT/lib/firmware/rtl_bt/rtl8822cs_config.bin" ] && \
        cp --update=none "$MNT/lib/firmware/rtl_bt/rtl8822cs_config.bin" "$MNT/lib/firmware/rtl_bt/rtl8822cs_config.bin.oem.bak" || true
fi

echo "== [3/6] Installing JMSD200A board overlays (audio, BT, LED, CEC, OP-TEE/VDEC, input) =="
cat > "$MNT/etc/fstab" <<FSTAB
UUID=$IMG_UUID / ext4 defaults,noatime 0 1
FSTAB
if [ -n "$ARCHIVE_UUID" ]; then
    mkdir -p "$MNT/mnt/archive"
    echo "UUID=$ARCHIVE_UUID /mnt/archive ext4 defaults,noatime,nofail,x-gvfs-show 0 2" >> "$MNT/etc/fstab"
fi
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

# Core JMSD200A hardware/audio/LED/CEC/storage overlays (always applied)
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
install -D -m 644 "$ROOTFS_OVR/85-jmsd200a-usb-hdd-shutdown.rules" "$MNT/etc/udev/rules.d/85-jmsd200a-usb-hdd-shutdown.rules"
install -D -m 644 "$ROOTFS_OVR/86-jmsd200a-bt-no-suspend.rules" "$MNT/etc/udev/rules.d/86-jmsd200a-bt-no-suspend.rules"
install -D -m 644 "$ROOTFS_OVR/desktop/80-jmsc200a-hide-emmc.rules" "$MNT/etc/udev/rules.d/80-jmsc200a-hide-emmc.rules"
install -D -m 644 "$ROOTFS_OVR/desktop/50-networkmanager-netdev.rules" "$MNT/etc/polkit-1/rules.d/50-networkmanager-netdev.rules"
CEC_KO=""
if [ -f "$ARTIFACTS/ao-cec-g12a-sc2.ko" ]; then
    CEC_KO="$ARTIFACTS/ao-cec-g12a-sc2.ko"
elif [ -f "$REPO_DIR/prebuilt/ao-cec-g12a-sc2.ko" ]; then
    CEC_KO="$REPO_DIR/prebuilt/ao-cec-g12a-sc2.ko"
fi
if [ -n "$CEC_KO" ]; then
    KVER="$(basename "$MOD_TAR" .tar.gz | sed 's/^modules-//')"
    echo "Installing SC2 HDMI-CEC module: $CEC_KO (kver=$KVER)"
    install -D -m 644 "$CEC_KO" "$MNT/lib/modules/$KVER/extra/ao-cec-g12a-sc2.ko"
fi

# OP-TEE real-RPMB + slot-aware VDEC firmware induction
install -D -m 755 "$ARTIFACTS/tee-supplicant" "$MNT/usr/local/sbin/tee-supplicant"
[ -f "$ARTIFACTS/optee-client-LICENSE" ] && install -D -m 644 "$ARTIFACTS/optee-client-LICENSE" "$MNT/usr/local/share/doc/optee-client/LICENSE"
install -D -m 755 "$ROOTFS_OVR/jmsd200a-vendorfw.py" "$MNT/usr/local/sbin/jmsd200a-vendorfw"
install -D -m 644 "$ROOTFS_OVR/50-jmsd200a-vendorfw.conf" "$MNT/etc/systemd/system/jmsc200a-vendorfw.service.d/50-jmsd200a.conf"
install -D -m 644 "$ROOTFS_OVR/61-jmsc200a-tee.rules" "$MNT/etc/udev/rules.d/61-jmsc200a-tee.rules"
install -D -m 644 "$ROOTFS_OVR/tee-supplicant.service" "$MNT/etc/systemd/system/tee-supplicant.service"
install -D -m 644 "$ROOTFS_OVR/50-jmsc200a-tee-supplicant.conf" "$MNT/etc/systemd/system/tee-supplicant.service.d/50-jmsc200a.conf"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-vdec.conf" "$MNT/etc/modprobe.d/jmsc200a-vdec.conf"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-vdec.service" "$MNT/etc/systemd/system/jmsc200a-vdec.service"

mkdir -p "$MNT/etc/systemd/system/multi-user.target.wants"
ln -sf /etc/systemd/system/jmsd200a-audio.service "$MNT/etc/systemd/system/multi-user.target.wants/jmsd200a-audio.service"
ln -sf /etc/systemd/system/tee-supplicant.service "$MNT/etc/systemd/system/multi-user.target.wants/tee-supplicant.service"
ln -sf /etc/systemd/system/jmsc200a-vdec.service "$MNT/etc/systemd/system/multi-user.target.wants/jmsc200a-vdec.service"

# Input / remotes (BLE 0509:0113 hwdb, NEC IR keymap, opt-in phone web remote)
install -D -m 644 "$ROOTFS_OVR/input/61-jmsd200a-ble-remote.hwdb" "$MNT/etc/udev/hwdb.d/61-jmsd200a-ble-remote.hwdb"
install -D -m 644 "$ROOTFS_OVR/input/jmsd200a.toml" "$MNT/etc/rc_keymaps/jmsd200a.toml"
install -D -m 755 "$ROOTFS_OVR/input/jmsd200a-webremote.py" "$MNT/usr/local/sbin/jmsd200a-webremote.py"
install -D -m 644 "$ROOTFS_OVR/input/jmsd200a-webremote.service" "$MNT/etc/systemd/system/jmsd200a-webremote.service"
if [ "$ENABLE_WEBREMOTE" = true ]; then
    ln -sf /etc/systemd/system/jmsd200a-webremote.service "$MNT/etc/systemd/system/multi-user.target.wants/jmsd200a-webremote.service"
fi

# USB OTG gadget, debug, boost (disabled by default), browser/widevine/bt-aac helpers
install -D -m 755 "$ROOTFS_OVR/jmsc200a-usb-mode.sh" "$MNT/usr/local/sbin/jmsc200a-usb-mode"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-usb-mode.service" "$MNT/etc/systemd/system/jmsc200a-usb-mode.service"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-usb0-nm.conf" "$MNT/etc/NetworkManager/conf.d/50-jmsc200a-usb0.conf"
install -D -m 755 "$ROOTFS_OVR/jmsc200a-debug.sh" "$MNT/usr/local/sbin/jmsc200a-debug"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-debug.service" "$MNT/etc/systemd/system/jmsc200a-debug.service"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-boost.conf.disabled" "$MNT/usr/local/share/jmsc200a/jmsc200a-boost.conf.disabled"
install -D -m 755 "$ROOTFS_OVR/jmsc200a-browser.sh" "$MNT/usr/local/sbin/jmsc200a-browser"
install -D -m 755 "$ROOTFS_OVR/jmsc200a-widevine.sh" "$MNT/usr/local/sbin/jmsc200a-widevine"
install -D -m 755 "$ROOTFS_OVR/jmsc200a-bt-aac.sh" "$MNT/usr/local/sbin/jmsc200a-bt-aac"

# Media / VA-API / Kodi / desktop overlays
install -D -m 644 "$ROOTFS_OVR/50-jmsc200a-vaapi.conf" "$MNT/etc/environment.d/50-jmsc200a-vaapi.conf"
install -D -m 644 "$ROOTFS_OVR/jmsc200a-vaapi.sh" "$MNT/etc/profile.d/jmsc200a-vaapi.sh"
install -D -m 644 "$ROOTFS_OVR/media/51-jmsc200a-firefox-rdd.conf" "$MNT/etc/environment.d/51-jmsc200a-firefox-rdd.conf"
install -D -m 644 "$ROOTFS_OVR/media/52-jmsc200a-gst-av1.conf" "$MNT/etc/environment.d/52-jmsc200a-gst-av1.conf"
install -D -m 644 "$ROOTFS_OVR/media/jmsc200a-gst-av1.sh" "$MNT/etc/profile.d/jmsc200a-gst-av1.sh"
install -D -m 644 "$ROOTFS_OVR/media/jmsc200a-firefox-policies.json" "$MNT/etc/firefox/policies/policies.json"
install -D -m 644 "$ROOTFS_OVR/media/jmsc200a-firefox-policies.json" "$MNT/etc/firefox-esr/policies/policies.json"
install -D -m 644 "$ROOTFS_OVR/media/MEDIA.txt" "$MNT/usr/local/share/doc/jmsc200a/MEDIA.txt"
install -D -m 755 "$ROOTFS_OVR/media/jmsc200a-kodi-session.sh" "$MNT/usr/local/bin/jmsc200a-kodi-session"
install -D -m 644 "$ROOTFS_OVR/media/jmsc200a-kodi.desktop" "$MNT/usr/share/wayland-sessions/jmsc200a-kodi.desktop"
install -D -m 644 "$ROOTFS_OVR/media/jmsc200a-kodi-menu.desktop" "$MNT/usr/local/share/applications/jmsc200a-kodi.desktop"
install -D -m 644 "$ROOTFS_OVR/media/kodi-guisettings.xml" "$MNT/etc/skel/.kodi/userdata/guisettings.xml"
install -D -m 644 "$ROOTFS_OVR/media/kodi-jio-ble-remote.xml" "$MNT/etc/skel/.kodi/userdata/keymaps/jio-ble-remote.xml"
install -D -m 644 "$ROOTFS_OVR/desktop/50-jmsc200a-switch-session.rules" "$MNT/etc/polkit-1/rules.d/50-jmsc200a-switch-session.rules"
install -D -m 755 "$ROOTFS_OVR/desktop/jmsc200a-hdmi-volume-once.sh" "$MNT/usr/local/bin/jmsc200a-hdmi-volume-once"
install -D -m 755 "$ROOTFS_OVR/desktop/jmsc200a-desktop-session.sh" "$MNT/usr/local/bin/jmsc200a-desktop-session"
install -D -m 755 "$ROOTFS_OVR/desktop/jmsc200a-lxqt-desktop.sh" "$MNT/usr/local/bin/jmsc200a-lxqt-desktop"
install -D -m 755 "$ROOTFS_OVR/desktop/jmsc200a-switch-session.sh" "$MNT/usr/local/sbin/jmsc200a-switch-session"
install -D -m 644 "$ROOTFS_OVR/desktop/jmsc200a-switch-session@.service" "$MNT/etc/systemd/system/jmsc200a-switch-session@.service"
install -D -m 755 "$ROOTFS_OVR/desktop/jmsc200a-greetd-config.sh" "$MNT/usr/local/sbin/jmsc200a-greetd-config"
install -D -m 644 "$ROOTFS_OVR/desktop/greetd-jmsc200a.conf" "$MNT/etc/systemd/system/greetd.service.d/50-jmsc200a.conf"
install -D -m 644 "$ROOTFS_OVR/desktop/zram-generator.conf" "$MNT/etc/systemd/zram-generator.conf"
install -D -m 644 "$ROOTFS_OVR/desktop/90-jmsc200a-zram.conf" "$MNT/etc/sysctl.d/90-jmsc200a-zram.conf"
install -D -m 644 "$ROOTFS_OVR/desktop/jmsc200a-sleep.conf" "$MNT/etc/systemd/sleep.conf.d/50-jmsc200a.conf"
install -D -m 644 "$ROOTFS_OVR/desktop/labwc-tv-keybinds.xml" "$MNT/usr/local/share/jmsc200a/labwc-tv-keybinds.xml"
install -D -m 644 "$ROOTFS_OVR/desktop/kanshi-1080p.conf" "$MNT/usr/local/share/jmsc200a/kanshi-1080p.conf"
if [ "$KANSHI_1080P" = true ]; then
    install -D -m 644 "$ROOTFS_OVR/desktop/kanshi-1080p.conf" "$MNT/etc/skel/.config/kanshi/config"
fi
install -D -m 644 "$ROOTFS_OVR/desktop/jmsc200a-labwc.pref" "$MNT/usr/local/share/jmsc200a/jmsc200a-labwc.pref"

if [ "$DESKTOP_MODE" = "full" ]; then
    install -D -m 644 "$ROOTFS_OVR/desktop/gtk-settings.ini" "$MNT/etc/skel/.config/gtk-3.0/settings.ini"
    install -D -m 644 "$ROOTFS_OVR/desktop/gtk-settings.ini" "$MNT/etc/skel/.config/gtk-4.0/settings.ini"
    install -D -m 644 "$ROOTFS_OVR/desktop/kvantum.kvconfig" "$MNT/etc/skel/.config/Kvantum/kvantum.kvconfig"
    install -D -m 644 "$ROOTFS_OVR/desktop/lxqt.conf" "$MNT/etc/skel/.config/lxqt/lxqt.conf"
    install -D -m 644 "$ROOTFS_OVR/desktop/labwc-autostart" "$MNT/etc/skel/.config/labwc/autostart"
    install -D -m 644 "$ROOTFS_OVR/desktop/labwc-environment" "$MNT/etc/skel/.config/labwc/environment"
    install -D -m 644 "$ROOTFS_OVR/media/mpv.conf" "$MNT/etc/skel/.config/mpv/mpv.conf"
    VAAPI_DEB="$(find "$ARTIFACTS" -maxdepth 1 -name 'jmsc200a-libva-v4l2-request_*_arm64.deb' | head -n 1)"
    if [ -n "$VAAPI_DEB" ]; then
        echo "Staging VA-API driver: $(basename "$VAAPI_DEB")"
        cp "$VAAPI_DEB" "$MNT/tmp/vaapi-driver.deb"
    fi
    if [ "$MESA_BACKPORTS" = true ]; then
        install -D -m 644 "$ROOTFS_OVR/jmsc200a-mesa-backports.pref" "$MNT/etc/apt/preferences.d/jmsc200a-mesa-backports.pref"
        echo "deb http://deb.debian.org/debian trixie-backports main" > "$MNT/etc/apt/sources.list.d/trixie-backports.list"
    fi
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
        if [ "$DESKTOP_MODE" = "prebuilt" ]; then
            echo "Skipping $base in prebuilt mode (already included in beta3.1 Desktop)"
            continue
        fi
        echo "Staging extra deb: $base"
        cp "$deb" "$MNT/tmp/extra-debs/"
    done
elif [ "$WITH_BT_AAC" = true ]; then
    BT_AAC_DEB="$(find "$REPO_DIR/out/debs" -maxdepth 1 -name 'jmsc200a-pipewire-bt-aac_*.deb' 2>/dev/null | sort -V | tail -n 1 || true)"
    if [ -n "$BT_AAC_DEB" ]; then
        mkdir -p "$MNT/tmp/extra-debs-nonfree"
        echo "Staging personal BT AAC deb: $(basename "$BT_AAC_DEB")"
        cp "$BT_AAC_DEB" "$MNT/tmp/extra-debs-nonfree/"
    else
        echo "WARN: --with-bt-aac passed but no jmsc200a-pipewire-bt-aac_*.deb found in $REPO_DIR/out/debs" >&2
    fi
fi

# Provision user
HASH="$(openssl passwd -6 "$PASS")"
if ! grep -q "^${UNAME}:" "$MNT/etc/passwd"; then
    echo "${UNAME}:x:1000:1000:${UNAME}:/home/${UNAME}:/bin/bash" >> "$MNT/etc/passwd"
    echo "${UNAME}:x:1000:" >> "$MNT/etc/group"
    echo "${UNAME}:${HASH}:20796:0:99999:7:::" >> "$MNT/etc/shadow"
    echo "${UNAME}:!::" >> "$MNT/etc/gshadow"
fi
mkdir -p "$MNT/home/${UNAME}"
cp -a "$MNT/etc/skel/." "$MNT/home/${UNAME}/" 2>/dev/null || true
if [ -n "$SSH_KEY_FILE" ]; then
    [ -f "$SSH_KEY_FILE" ] || { echo "Missing --ssh-key file: $SSH_KEY_FILE" >&2; exit 1; }
    mkdir -p "$MNT/home/${UNAME}/.ssh"
    touch "$MNT/home/${UNAME}/.ssh/authorized_keys"
    KEY_LINE="$(cat "$SSH_KEY_FILE")"
    grep -qxF "$KEY_LINE" "$MNT/home/${UNAME}/.ssh/authorized_keys" || echo "$KEY_LINE" >> "$MNT/home/${UNAME}/.ssh/authorized_keys"
    chmod 700 "$MNT/home/${UNAME}/.ssh"
    chmod 600 "$MNT/home/${UNAME}/.ssh/authorized_keys"
    echo "  SSH key : installed $SSH_KEY_FILE -> /home/${UNAME}/.ssh/authorized_keys"
fi
chown -R 1000:1000 "$MNT/home/${UNAME}"
for g in sudo adm systemd-journal audio video render input plugdev netdev dialout bluetooth; do
    if grep -q "^${g}:" "$MNT/etc/group" && ! grep -qE "^${g}:.*(,|:)${UNAME}(,|$)" "$MNT/etc/group"; then
        sed -i -E "s/^(${g}:[^:]*:[^:]*:)(.+)$/\1\2,${UNAME}/; s/^(${g}:[^:]*:[^:]*:)$/\1${UNAME}/" "$MNT/etc/group"
    fi
done

echo "== [4/6] Entering QEMU aarch64 chroot ($DESKTOP_MODE mode) =="
if [ "$NEED_QEMU_COPY" = true ]; then
    cp "$QEMU_BIN" "$MNT/usr/bin/qemu-aarch64-static"
    COPIED_QEMU="$MNT/usr/bin/qemu-aarch64-static"
fi
printf '#!/bin/sh\nexit 101\n' > "$MNT/usr/sbin/policy-rc.d"
chmod 755 "$MNT/usr/sbin/policy-rc.d"
[ -L "$MNT/etc/resolv.conf" ] || [ -f "$MNT/etc/resolv.conf" ] && mv "$MNT/etc/resolv.conf" "$MNT/etc/resolv.conf.jmsd-bak"
cp -L /etc/resolv.conf "$MNT/etc/resolv.conf"

mount -t proc proc "$MNT/proc"
mount -t sysfs sysfs "$MNT/sys"
mount --bind /dev "$MNT/dev"
mount --bind /dev/pts "$MNT/dev/pts"
mount -t tmpfs tmpfs "$MNT/run"

PKGS=(locales systemd-zram-generator dmsetup v4l-utils ir-keytable curl earlyoom rtkit)
if [ "$DESKTOP_MODE" = "full" ] && [ "$DE" != "none" ]; then
    if [ "$DM" = "greetd" ]; then
        PKGS+=(greetd tuigreet)
    else
        PKGS+=(lightdm lightdm-gtk-greeter)
    fi
    PKGS+=(
        xserver-xorg-core xserver-xorg-input-libinput
        libgl1-mesa-dri mesa-libgallium libegl-mesa0 libegl1 libgles2 libgbm1 mesa-utils dbus-x11
        blueman udisks2 gvfs
        fonts-dejavu fonts-noto-color-emoji
        pipewire pipewire-pulse pipewire-alsa wireplumber libspa-0.2-bluetooth dbus-user-session
        libva2 libva-drm2 libva-wayland2 vainfo
        gstreamer1.0-tools gstreamer1.0-plugins-base gstreamer1.0-plugins-base-apps
        gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-x gstreamer1.0-gl
        mpv
    )
    if [ "$DE" = "lxqt" ]; then
        # Complete Wayland desktop set matching upstream build-desktop.sh
        PKGS+=(
            labwc xwayland swaybg wlr-randr kanshi wdisplays wlopm wtype
            lxqt-session lxqt-panel lxqt-runner lxqt-config lxqt-about
            lxqt-policykit lxqt-notificationd lxqt-qtplugin lxqt-themes lxqt-sudo
            pcmanfm-qt qterminal featherpad lximage-qt
            nm-tray pavucontrol-qt
            qt6-wayland xdg-desktop-portal-lxqt xdg-desktop-portal-wlr xdg-user-dirs xdg-utils
            qt6-style-kvantum qt-style-kvantum-themes
            breeze-icon-theme breeze-cursor-theme adwaita-icon-theme
            papirus-icon-theme qt6-svg-plugins showtime
        )
        [ "$DM" = "lightdm" ] && PKGS+=(openbox)
    else
        PKGS+=(xfce4 xfce4-terminal thunar-volman network-manager-gnome pavucontrol pulseaudio-utils)
    fi
    [ "$INSTALL_BROWSER" = true ] && PKGS+=(firefox-esr)
fi

cat > "$MNT/tmp/jmsd_chroot_setup.sh" <<CHROOT_EOF
#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
APT_OPTS="-o Acquire::ForceIPv4=true -o Acquire::Retries=5 -o Acquire::http::Timeout=30"

if [ "$DESKTOP_MODE" = "full" ]; then
    apt-get \$APT_OPTS update
    apt-get \$APT_OPTS install -y --no-install-recommends ${PKGS[*]}
    if [ "$MESA_BACKPORTS" = "true" ]; then
        apt-get \$APT_OPTS install -y -t trixie-backports libgl1-mesa-dri mesa-libgallium libegl-mesa0 libglx-mesa0 libgbm1 || true
        dpkg-query -W libegl-mesa0 libgl1-mesa-dri mesa-libgallium 2>/dev/null || true
    fi
    if [ -f /tmp/vaapi-driver.deb ]; then
        dpkg -i /tmp/vaapi-driver.deb || apt-get \$APT_OPTS install -y --no-install-recommends -f
        rm -f /tmp/vaapi-driver.deb
    fi
else
    # prebuilt desktop mode: add JMSD200A helpers without touching patched Mesa/labwc
    NEED_PKGS=""
    for p in earlyoom rtkit ir-keytable v4l-utils wvkbd nm-connection-editor wtype; do
        dpkg -s "\$p" >/dev/null 2>&1 || NEED_PKGS="\$NEED_PKGS \$p"
    done
    if [ -n "\$NEED_PKGS" ]; then
        apt-get \$APT_OPTS update
        apt-get \$APT_OPTS install -y --no-install-recommends \$NEED_PKGS
    fi
fi

if [ "$DE" != "none" ] && [ ! -e /usr/local/bin/xterm ] && ! command -v xterm >/dev/null 2>&1 && command -v qterminal >/dev/null 2>&1; then
    printf '#!/bin/sh\nexec qterminal "$@"\n' > /usr/local/bin/xterm
    chmod 755 /usr/local/bin/xterm
fi

if [ -n "$TZ_NAME" ] && [ -f "/usr/share/zoneinfo/$TZ_NAME" ]; then
    ln -sf "/usr/share/zoneinfo/$TZ_NAME" /etc/localtime
    echo "$TZ_NAME" > /etc/timezone
fi

# Optional safe firmware-realtek install (preserves unit rtl8822cs_config.bin!)
if [ "$INSTALL_REALTEK_FW" = "true" ]; then
    [ -f /lib/firmware/rtl_bt/rtl8822cs_config.bin ] && cp -f /lib/firmware/rtl_bt/rtl8822cs_config.bin /tmp/rtl8822cs_config.bin.keep
    apt-get \$APT_OPTS update
    apt-get \$APT_OPTS install -y --no-install-recommends firmware-realtek
    if [ -f /tmp/rtl8822cs_config.bin.keep ]; then
        install -m 644 /tmp/rtl8822cs_config.bin.keep /lib/firmware/rtl_bt/rtl8822cs_config.bin
        rm -f /tmp/rtl8822cs_config.bin.keep
    fi
fi

if command -v depmod >/dev/null 2>&1; then
    for kd in /lib/modules/*; do
        [ -d "\$kd" ] && depmod -a "\$(basename "\$kd")" || true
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

# Only pin labwc 0.8.3-1jmsc* if a patched jmsc build is actually installed
if dpkg-query -W -f '\${Version}' labwc 2>/dev/null | grep -q jmsc; then
    install -D -m 644 /usr/local/share/jmsc200a/jmsc200a-labwc.pref /etc/apt/preferences.d/jmsc200a-labwc
fi

if [ -f /etc/locale.gen ]; then
    sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
    command -v locale-gen >/dev/null 2>&1 && locale-gen en_US.UTF-8 || true
    command -v update-locale >/dev/null 2>&1 && update-locale LANG=en_US.UTF-8 || true
elif [ ! -s /etc/default/locale ]; then
    echo 'LANG=C.UTF-8' > /etc/default/locale
fi
command -v systemd-hwdb >/dev/null 2>&1 && systemd-hwdb update || true

if [ -f /etc/rc_keymaps/jmsd200a.toml ] && [ -f /etc/rc_maps.cfg ]; then
    grep -qE '^meson-ir[[:space:]]+\*[[:space:]]+jmsd200a\.toml$' /etc/rc_maps.cfg || \
        echo 'meson-ir * jmsd200a.toml' >> /etc/rc_maps.cfg
fi

for s in 256x256 128x128 64x64 48x48; do
    f="/opt/jmsc200a-media/share/icons/hicolor/\$s/apps/kodi.png"
    if [ -f "\$f" ] && [ -f /usr/local/share/applications/jmsc200a-kodi.desktop ]; then
        sed -i "s|^Icon=.*|Icon=\$f|" /usr/local/share/applications/jmsc200a-kodi.desktop
        break
    fi
done

mkdir -p /etc/systemd/journald.conf.d
cat > /etc/systemd/journald.conf.d/50-jmsd-size.conf <<'JRNL'
[Journal]
SystemMaxUse=50M
JRNL
cat > /etc/default/earlyoom <<'EOOM'
EARLYOOM_ARGS="-r 60 -m 10 -s 10 --avoid '(^|/)(init|systemd|sshd|greetd|labwc|Xwayland|lightdm|pipewire|wireplumber)$'"
EOOM
systemctl enable earlyoom 2>/dev/null || true

if [ "$DE" != "none" ]; then
    if [ "$DESKTOP_MODE" = "full" ] && [ "$DE" = "lxqt" ]; then
        S=/etc/skel/.config
        mkdir -p "\$S/lxqt" "\$S/labwc" "\$S/autostart" "\$S/pcmanfm-qt/lxqt"
        printf '[General]\n__userfile__=true\ncompositor=labwc\nleave_confirmation=true\n' > "\$S/lxqt/session.conf"
        printf '[Desktop Entry]\nType=Application\nName=XScreenSaver\nHidden=true\n' > "\$S/autostart/lxqt-xscreensaver-autostart.desktop"
        if [ -f /usr/share/lxqt/wayland/labwc/rc.xml ]; then
            cp -a /usr/share/lxqt/wayland/labwc/. "\$S/labwc/"
            sed -i \
                -e '/<keybind key="W-Return">/{N;N;/alacritty/d}' \
                -e '/<keybind key="A-F3">/{N;N;/bemenu-run/d}' \
                -e '/<keybind key="A-Space">/{N;N;/client-menu/d}' \
                -e '/<keybind key="W-l">/{N;N;/lockscreen/d}' \
                -e '/<keybind key="XF86_MonBrightness\(Up\|Down\)">/{N;N;/lxqt-config-brightness/d}' \
                -e 's|command="amixer sset Master 5%-"|command="wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-"|' \
                -e 's|command="amixer sset Master 5%+"|command="wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+"|' \
                -e 's|command="amixer sset Master toggle"|command="wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"|' \
                "\$S/labwc/rc.xml"
            if [ -f /usr/local/share/jmsc200a/labwc-tv-keybinds.xml ] && ! grep -q 'jmsc200a-lxqt-desktop menu' "\$S/labwc/rc.xml"; then
                awk -v f="/usr/local/share/jmsc200a/labwc-tv-keybinds.xml" '
                    !done && /<keybind key="W-p">/ { while ((getline l < f) > 0) print l; done = 1 }
                    { print }' "\$S/labwc/rc.xml" > "\$S/labwc/rc.xml.new" \
                    && mv "\$S/labwc/rc.xml.new" "\$S/labwc/rc.xml"
            fi
        fi
        # Clean LXQt panel for labwc (drop desktopswitch, showdesktop, X11 tray that glitch on Wayland)
        for p in /etc/xdg/lxqt/panel.conf /usr/share/lxqt/panel.conf; do
            if [ -f "\$p" ]; then
                sed -e 's/^panelSize=.*/panelSize=48/' -e 's/^iconSize=.*/iconSize=32/' "\$p" > "\$S/lxqt/panel.conf"
                awk '
                    BEGIN { drop["desktopswitch"] = drop["showdesktop"] = drop["tray"] = 1 }
                    /^\[/ { sec = substr(\$0, 2, length(\$0) - 2); skip = (sec in drop); if (skip) next }
                    skip { next }
                    sec == "panel1" && /^plugins=/ {
                        m = split(substr(\$0, 9), a, ","); out = ""
                        for (i = 1; i <= m; i++) {
                            gsub(/^[ \t]+|[ \t]+$/, "", a[i])
                            if (a[i] != "" && !(a[i] in drop)) out = out (out == "" ? "" : ",") a[i]
                        }
                        print "plugins=" out; next
                    }
                    { print }' "\$S/lxqt/panel.conf" > "\$S/lxqt/panel.conf.new" \
                    && mv "\$S/lxqt/panel.conf.new" "\$S/lxqt/panel.conf"
                break
            fi
        done
    fi

    if [ "$DESKTOP_MODE" = "prebuilt" ] && [ -f /etc/skel/.config/labwc/rc.xml ] && [ -f /usr/local/share/jmsc200a/labwc-tv-keybinds.xml ]; then
        if ! grep -q 'key="XF86HomePage"' /etc/skel/.config/labwc/rc.xml; then
            sed -n '/<!-- JioSTB BLE Remote/,\$p' /usr/local/share/jmsc200a/labwc-tv-keybinds.xml > /tmp/jio-kb.xml
            awk -v f="/tmp/jio-kb.xml" '
                !done && /<keybind key="C-A-Delete">/ { print; found_cad=1; next }
                found_cad && /<\/keybind>/ { print; while ((getline l < f) > 0) print l; found_cad=0; done=1; next }
                { print }' /etc/skel/.config/labwc/rc.xml > /etc/skel/.config/labwc/rc.xml.new \
                && mv /etc/skel/.config/labwc/rc.xml.new /etc/skel/.config/labwc/rc.xml
            rm -f /tmp/jio-kb.xml
        fi
    fi

    # Always sync clean /etc/skel defaults into user home
    cp -a /etc/skel/. "/home/$UNAME/" 2>/dev/null || true
    chown -R 1000:1000 "/home/$UNAME"

    if [ "$DM" = "greetd" ]; then
        mkdir -p /etc/jmsc200a /etc/greetd /usr/local/share/jmsc200a/sessions
        if [ "$AUTOLOGIN" != "true" ]; then
            touch /etc/jmsc200a/no-autologin
        else
            rm -f /etc/jmsc200a/no-autologin
            echo lxqt > /etc/jmsc200a/autologin-session
        fi
        for s in lxqt-wayland.desktop jmsc200a-kodi.desktop; do
            [ -f "/usr/share/wayland-sessions/\$s" ] && cp "/usr/share/wayland-sessions/\$s" "/usr/local/share/jmsc200a/sessions/\$s"
        done
        if [ -f /usr/local/share/jmsc200a/sessions/lxqt-wayland.desktop ]; then
            sed -i 's|^Exec=.*|Exec=/usr/local/bin/jmsc200a-desktop-session|' /usr/local/share/jmsc200a/sessions/lxqt-wayland.desktop
        fi
        ln -sf /usr/lib/systemd/system/greetd.service /etc/systemd/system/display-manager.service
        ln -sf /usr/lib/systemd/system/graphical.target /etc/systemd/system/default.target
        [ -x /usr/local/sbin/jmsc200a-greetd-config ] && /usr/local/sbin/jmsc200a-greetd-config || true
    else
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
    fi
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
echo "IMAGE READY! (mode=$DESKTOP_MODE, dm=$DM)"
echo "  Write to USB partition: sudo ./install.sh --write-usb --img $OUT_IMG --dev /dev/sdX1"
echo "  On first boot in Debian, extract VDEC FW RO from vendor_b:"
echo "    sudo /usr/local/sbin/jmsd200a-vendorfw --super /dev/super && sudo systemctl restart jmsc200a-vdec"
echo "  Boot command: ./install.sh --boot-usb --stb-ip <IP> --uuid $IMG_UUID --extra-args \"usb-storage.quirks=0bc2:2312:u\""
