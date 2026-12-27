#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Run INSIDE Debian 13 (beta3) on the JMSD200A (requires internet on wlan0/end0):
#   sudo bash ~/setup_desktop_and_vdec.sh [--de lxqt|xfce] [--browser] [--autologin USER] [--skip-desktop]
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "Run with sudo: sudo bash $0 ..." >&2; exit 1; }

DE="lxqt"
INSTALL_BROWSER=false
AUTOLOGIN_USER=""
SKIP_DESKTOP=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --de) DE="$2"; shift 2 ;;
        --browser) INSTALL_BROWSER=true; shift ;;
        --autologin) AUTOLOGIN_USER="$2"; shift 2 ;;
        --skip-desktop) SKIP_DESKTOP=true; shift ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

APT_OPTS=(-o Acquire::ForceIPv4=true -o Acquire::Retries=5 -o Acquire::http::Timeout=30)

echo "== [1/5] Fix en_US.UTF-8 locale & install dmsetup + zram-tools =="
apt-get "${APT_OPTS[@]}" update
DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" install -y --no-install-recommends locales zram-tools dmsetup
sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
locale-gen en_US.UTF-8
update-locale LANG=en_US.UTF-8

cat > /etc/default/zramswap <<'ZRAM'
ALGO=zstd
PERCENT=50
PRIORITY=100
ZRAM
systemctl restart zramswap || true

echo "== [2/5] Copy VDEC firmware RO from Android super (LP slots 1/0/2) & start VDEC =="
if [ -x /usr/local/sbin/jmsd200a-vendorfw ] && [ -e /dev/super ]; then
    if [ ! -f /lib/firmware/video_ucode.bin ] || [ ! -f /lib/optee_armtz/526fc4fc-7ee6-4a12-96e3-83da9565bce8.ta ]; then
        /usr/local/sbin/jmsd200a-vendorfw --super /dev/super || echo "WARN: VDEC firmware copy failed (non-fatal)."
    fi
fi
udevadm control --reload-rules
udevadm trigger --subsystem-match=sound --subsystem-match=tee --subsystem-match=mmc_rpmb || true
systemctl daemon-reload
systemctl enable --now tee-supplicant.service || true
systemctl enable --now jmsc200a-vdec.service || true

if [ "$SKIP_DESKTOP" = true ]; then
    echo "== Skipping desktop (--skip-desktop) =="
else
    echo "== [3/5] Install lightweight desktop ($DE) + LightDM + PipeWire trays =="
    PKGS=(
        lightdm lightdm-gtk-greeter
        xserver-xorg-core xserver-xorg-input-libinput
        libgl1-mesa-dri mesa-utils dbus-x11
        network-manager-gnome blueman pavucontrol pulseaudio-utils
        fonts-dejavu fonts-noto-color-emoji
    )
    if [ "$DE" = "lxqt" ]; then
        PKGS+=(openbox lxqt-core lxqt-panel pcmanfm-qt qterminal featherpad)
    else
        PKGS+=(xfce4 xfce4-terminal thunar-volman)
    fi
    [ "$INSTALL_BROWSER" = true ] && PKGS+=(firefox-esr)
    DEBIAN_FRONTEND=noninteractive apt-get "${APT_OPTS[@]}" install -y --no-install-recommends "${PKGS[@]}"

    echo "== [4/5] Configure LightDM & LXQt wallpaper (preserving DPMS-off 10-meson.conf) =="
    mkdir -p /etc/lightdm/lightdm.conf.d
    cat > /etc/lightdm/lightdm.conf.d/50-jmsd.conf <<EOF
[Seat:*]
user-session=${DE}
$( [ -n "$AUTOLOGIN_USER" ] && printf "autologin-user=%s\nautologin-user-timeout=0\n" "$AUTOLOGIN_USER" )
EOF
    if [ "$DE" = "lxqt" ] && [ -n "$AUTOLOGIN_USER" ] && [ -f /usr/share/lxqt/wallpapers/origami-dark.png ]; then
        HOMEDIR="/home/${AUTOLOGIN_USER}"
        rm -f "$HOMEDIR/.config/pcmanfm-qt/lxqt/settings.conf.lock"
        mkdir -p "$HOMEDIR/.config/pcmanfm-qt/lxqt"
        cat > "$HOMEDIR/.config/pcmanfm-qt/lxqt/settings.conf" <<'WP'
[Desktop]
BgColor=#000000
Wallpaper=/usr/share/lxqt/wallpapers/origami-dark.png
WallpaperMode=zoom
WP
        chown -R "${AUTOLOGIN_USER}:${AUTOLOGIN_USER}" "$HOMEDIR/.config/pcmanfm-qt"
    fi
    systemctl enable lightdm
    systemctl set-default graphical.target
fi

echo "== [5/5] Clean apt cache =="
apt-get clean
df -h /
echo ""
echo "DONE! Note: Debian 13 ships Mesa 25.0.7; upstream beta3 recommends Mesa 26.x"
echo "from trixie-backports if you encounter Mali-G31 GPU hangs (slow on USB flash drives)."
