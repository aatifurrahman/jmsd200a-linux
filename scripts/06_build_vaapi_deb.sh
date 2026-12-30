#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Ubuntu-26.04-friendly builder for jmsc200a-libva-v4l2-request_1.2-5jmsc1_arm64.deb
# (megi's VA-API driver for V4L2 stateless decoders, GPL-3.0-or-later).
#
# Reuses out/main-rootfs.tar.gz + Ubuntu 26.04's qemu-aarch64 (qemu-user +
# qemu-user-binfmt) — zero debootstrap or qemu-aarch64-static required.
#
# Usage:
#   sudo bash scripts/06_build_vaapi_deb.sh [--artifacts ./out] [--out ./out] [--chroot ./out/vaapi-chroot]
set -euo pipefail

[ "$(id -u)" = 0 ] || { echo "Run with sudo: sudo bash $0 ..." >&2; exit 1; }

SRC_URL="https://xff.cz/git/libva-v4l2_request"
TAG="1.2"
COMMIT="0a5aa2b3a78094bca2c4e8d79315bc6b6444ce57"
TREE_SHA256="f67d592e6472e865299db5a9e169bc35d396b5fadd953f6a44e0a2960172520d"
PKG="jmsc200a-libva-v4l2-request"
VER="${TAG}-5jmsc1"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PATCH_DIR="$(readlink -f "$SCRIPT_DIR/../build/patches/libva-v4l2-request")"

ARTIFACTS="./out"
OUT_DIR="./out"
CHROOT_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --artifacts) ARTIFACTS="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        --chroot) CHROOT_DIR="$2"; shift 2 ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

ARTIFACTS="$(readlink -f "$ARTIFACTS")"
mkdir -p "$OUT_DIR"
OUT_DIR="$(readlink -f "$OUT_DIR")"
[ -f "$ARTIFACTS/main-rootfs.tar.gz" ] || { echo "Missing $ARTIFACTS/main-rootfs.tar.gz (run scripts/01_build_artifacts.py)" >&2; exit 1; }

for req in git sha256sum tar dpkg-deb file; do
    command -v "$req" >/dev/null || { echo "Missing host tool: $req" >&2; exit 1; }
done

QEMU_BIN="$(command -v qemu-aarch64-static || command -v qemu-aarch64 || true)"
[ -n "$QEMU_BIN" ] || { echo "Missing qemu-aarch64 (Ubuntu 26.04: sudo apt install qemu-user qemu-user-binfmt)" >&2; exit 1; }
BM_ENTRY="/proc/sys/fs/binfmt_misc/qemu-aarch64"
[ -f "$BM_ENTRY" ] || { echo "binfmt_misc entry $BM_ENTRY missing (install qemu-user-binfmt)" >&2; exit 1; }
NEED_QEMU_COPY=false
grep -q '^flags:.*F' "$BM_ENTRY" 2>/dev/null || NEED_QEMU_COPY=true

DL="$OUT_DIR/.dl"
mkdir -p "$DL"
G="$DL/libva-v4l2_request.git"
if ! git -C "$G" cat-file -e "${COMMIT}^{commit}" 2>/dev/null; then
    echo "== [1/5] Fetching $SRC_URL (bare clone; xff.cz uses dumb HTTP) =="
    rm -rf "$G"
    git clone -q --bare "$SRC_URL" "$G"
fi
GOT_SHA="$(git -C "$G" archive --format=tar "$COMMIT" | sha256sum | cut -d' ' -f1)"
[ "$GOT_SHA" = "$TREE_SHA256" ] || { echo "ABORT: source tree SHA-256 mismatch ($GOT_SHA != $TREE_SHA256)" >&2; exit 1; }
SOURCE_DATE_EPOCH="$(git -C "$G" log -1 --format=%ct "$COMMIT")"
export SOURCE_DATE_EPOCH

TMP_CHROOT=false
if [ -z "$CHROOT_DIR" ]; then
    CHROOT_DIR="$(mktemp -d /tmp/jmsd_vaapi_chroot.XXXXXX)"
    TMP_CHROOT=true
else
    mkdir -p "$CHROOT_DIR"
    CHROOT_DIR="$(readlink -f "$CHROOT_DIR")"
fi

COPIED_QEMU=""
cleanup() {
    set +e
    [ -n "$COPIED_QEMU" ] && rm -f "$COPIED_QEMU"
    for sub in dev/pts dev sys proc run; do
        mountpoint -q "$CHROOT_DIR/$sub" && umount -l "$CHROOT_DIR/$sub"
    done
    if [ "$TMP_CHROOT" = true ]; then
        rm -rf "$CHROOT_DIR"
    fi
}
trap cleanup EXIT

if [ ! -f "$CHROOT_DIR/.jmsd-vaapi-root" ]; then
    echo "== [2/5] Preparing arm64 Debian 13 build root from main-rootfs.tar.gz =="
    tar --numeric-owner -xpf "$ARTIFACTS/main-rootfs.tar.gz" -C "$CHROOT_DIR"
    echo "deb http://deb.debian.org/debian trixie-backports main" > "$CHROOT_DIR/etc/apt/sources.list.d/trixie-backports.list"
    printf '#!/bin/sh\nexit 101\n' > "$CHROOT_DIR/usr/sbin/policy-rc.d"
    chmod 755 "$CHROOT_DIR/usr/sbin/policy-rc.d"
    rm -f "$CHROOT_DIR/etc/resolv.conf"
    cp -L /etc/resolv.conf "$CHROOT_DIR/etc/resolv.conf"
    touch "$CHROOT_DIR/.jmsd-vaapi-root"
else
    echo "== [2/5] Reusing existing arm64 build root: $CHROOT_DIR =="
    rm -f "$CHROOT_DIR/etc/resolv.conf"
    cp -L /etc/resolv.conf "$CHROOT_DIR/etc/resolv.conf"
fi

if [ "$NEED_QEMU_COPY" = true ]; then
    COPIED_QEMU="$CHROOT_DIR/usr/bin/$(basename "$QEMU_BIN")"
    cp "$QEMU_BIN" "$COPIED_QEMU"
    chmod 755 "$COPIED_QEMU"
fi

mount -t proc proc "$CHROOT_DIR/proc"
mount -t sysfs sysfs "$CHROOT_DIR/sys"
mount --bind /dev "$CHROOT_DIR/dev"
mount --bind /dev/pts "$CHROOT_DIR/dev/pts"
mount -t tmpfs tmpfs "$CHROOT_DIR/run"

echo "== [3/5] Installing build deps (incl. trixie-backports linux-libc-dev) =="
B="/build/libva-v4l2-request"
rm -rf "$CHROOT_DIR$B"
mkdir -p "$CHROOT_DIR$B/src"
git -C "$G" archive --format=tar "$COMMIT" | tar -C "$CHROOT_DIR$B/src" -xf -
PATCHES=""
for p in "$PATCH_DIR"/*.patch; do
    [ -f "$p" ] || continue
    echo "  patch $(basename "$p")"
    patch -d "$CHROOT_DIR$B/src" -p1 --forward --batch < "$p" >/dev/null || { echo "ABORT: patch failed: $p" >&2; exit 1; }
    PATCHES="$PATCHES $(basename "$p")"
done

cat > "$CHROOT_DIR/tmp/build_vaapi.sh" <<EOF
#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C
APT_OPTS="-o Acquire::ForceIPv4=true -o Acquire::Retries=5 -o Acquire::http::Timeout=30"
apt-get \$APT_OPTS update -q
apt-get \$APT_OPTS install -y -q -t trixie-backports linux-libc-dev
apt-get \$APT_OPTS install -y -q --no-install-recommends build-essential meson ninja-build pkgconf libva-dev libdrm-dev
cd "$B/src"
meson setup ../build --prefix=/usr --buildtype=release -Db_ndebug=true
ninja -C ../build
DESTDIR="$B/root" ninja -C ../build install
EOF
chmod 755 "$CHROOT_DIR/tmp/build_vaapi.sh"
echo "== [4/5] Building libva-v4l2-request ($TAG @ ${COMMIT:0:12}) =="
chroot "$CHROOT_DIR" /tmp/build_vaapi.sh
rm -f "$CHROOT_DIR/tmp/build_vaapi.sh"

R="$CHROOT_DIR$B/root"
SO="$(find "$R" -name 'v4l2_request_drv_video.so' | head -n 1)"
[ -n "$SO" ] || { echo "ABORT: v4l2_request_drv_video.so not built" >&2; exit 1; }
file -b "$SO" | grep -q 'ARM aarch64' || { echo "ABORT: not arm64: $(file -b "$SO")" >&2; exit 1; }
echo "Compiled-in stateless codec controls:"
grep -E 'HAVE_V4L2_CTRL_[A-Z0-9]+ 1' "$CHROOT_DIR$B/build/config.h" | sed 's/^/  /' || true

echo "== [5/5] Packaging .deb =="
D="$R/usr/share/doc/$PKG"
mkdir -p "$D" "$R/DEBIAN"
install -m 644 "$CHROOT_DIR$B/src/COPYING" "$D/COPYING"
install -m 644 "$CHROOT_DIR$B/src/README" "$D/README"
for p in "$PATCH_DIR"/*.patch; do
    [ -f "$p" ] && install -m 644 "$p" "$D/"
done
cat > "$D/copyright" <<EOF
libva-v4l2_request $TAG ($COMMIT) with JMSC200A patches:$PATCHES
Source: $SRC_URL
Copyright: Ondrej Jirman (megi) and contributors; based on bootlin's libva-v4l2-request
License: GPL-3.0-or-later (full text: COPYING)
Built for JMSD200A Debian 13 (trixie) by scripts/06_build_vaapi_deb.sh.
EOF

SIZE_KB="$(du -sk --exclude=DEBIAN "$R" | cut -f1)"
cat > "$R/DEBIAN/control" <<EOF
Package: $PKG
Version: $VER
Architecture: arm64
Maintainer: JMSD200A Linux <noreply@invalid>
Installed-Size: $SIZE_KB
Depends: libva2 (>= 2.22), libva-drm2, libdrm2, libc6
Section: video
Priority: optional
Homepage: $SRC_URL
Description: VA-API driver for V4L2 stateless video decoders
 Lets VA-API programs (mpv, ffmpeg, Firefox, Brave) use the JMSD200A's
 hardware video decoder (/dev/video1, aml-vdec-drv). Select it with
 LIBVA_DRIVER_NAME=v4l2_request.
EOF

DEB_OUT="$OUT_DIR/${PKG}_${VER}_arm64.deb"
find "$R" -exec touch -h -d "@${SOURCE_DATE_EPOCH}" {} +
dpkg-deb --root-owner-group -Zxz --build "$R" "$DEB_OUT" >/dev/null
sha256sum "$DEB_OUT" > "$DEB_OUT.sha256"
ls -lh "$DEB_OUT"
cat "$DEB_OUT.sha256"
echo ""
echo "DONE! Install on the STB:"
echo "  scp $DEB_OUT rootfs/50-jmsc200a-vaapi.conf rootfs/jmsc200a-vaapi.sh aatif@<STB_IP>:/tmp/"
echo "  ssh aatif@<STB_IP> 'sudo dpkg -i /tmp/${PKG}_${VER}_arm64.deb && sudo install -D -m 644 /tmp/50-jmsc200a-vaapi.conf /etc/environment.d/50-jmsc200a-vaapi.conf && sudo install -D -m 644 /tmp/jmsc200a-vaapi.sh /etc/profile.d/jmsc200a-vaapi.sh'"
echo "  (On Mesa 26.1, add opengl-glfinish=yes to ~/.config/mpv/mpv.conf to avoid close-window GPU faults.)"
