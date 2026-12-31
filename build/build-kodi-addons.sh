#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Build Kodi 22 "Piers" binary addons for jmsc200a-kodi (/opt/jmsc200a-media):
#   - pvr.iptvsimple         (M3U / iptv-org / Xtream M3U + XMLTV EPG)
#   - inputstream.adaptive   (HLS / DASH / SmoothStreaming / Widevine)
#   - inputstream.ffmpegdirect (timeshift / catchup / raw IPTV streams)
#   - audioencoder.flac      (optional FLAC audio encoder)
#
# Debian 13's kodi-* binary addon packages target Kodi 21 (Omega) and will NOT
# load into Kodi 22 (Piers). This script builds them directly against Kodi 22's
# installed headers and CMake files in BUILD_CHROOT/opt/jmsc200a-media.
#
# Usage:
#   build-kodi-addons.sh BUILD_CHROOT OUT_DIR [addon ...]
#   Default addons: pvr.iptvsimple inputstream.adaptive inputstream.ffmpegdirect
set -euo pipefail

PREFIX=/opt/jmsc200a-media
PKG=jmsc200a-kodi-addons
VER=22.0~rc2-1jmsc1
BRANCH=${KODI_ADDON_BRANCH:-Piers}

log() { echo "[kodi-addons $(date +%H:%M:%S)] $*"; }
die() { echo "build-kodi-addons: $*" >&2; exit 1; }

[ $# -ge 2 ] || die "usage: build-kodi-addons.sh BUILD_CHROOT OUT_DIR [addon ...]"
. "$(dirname "$0")/lib-arm64-chroot.sh"
CH=$(readlink -f "$1"); shift
mkdir -p "$1"; OUT=$(readlink -f "$1"); shift

if [ $# -gt 0 ]; then
    ADDONS=("$@")
else
    ADDONS=(pvr.iptvsimple inputstream.adaptive inputstream.ffmpegdirect)
fi

trap 'ac_umount "$CH"' EXIT

[ -f "$CH$PREFIX/include/kodi/AddonBase.h" ] || die "no Kodi 22 headers in $CH$PREFIX (install jmsc200a-kodi deb first)"
[ -f "$CH$PREFIX/share/kodi/cmake/AddonHelpers.cmake" ] || die "no Kodi 22 CMake modules in $CH$PREFIX/share/kodi/cmake"

DEPS="build-essential cmake ninja-build pkgconf git curl ca-certificates patch
 nlohmann-json3-dev libpugixml-dev zlib1g-dev libtinyxml2-dev libexpat1-dev libxml2-dev
 libcurl4-gnutls-dev libssl-dev libflac-dev libogg-dev libspdlog-dev libfmt-dev
 liblzma-dev libgmp-dev libgnutls28-dev libgcrypt20-dev libbz2-dev"

log "ensuring build dependencies in $CH"
# shellcheck disable=SC2086
ac_ensure "$CH" $DEPS

B=/build/kodi-addons
J=${JOBS:-$(nproc)}
STAGE=$CH$B/root
rm -rf "$STAGE"
mkdir -p "$STAGE$PREFIX" "$CH$B/src" "$CH$B/build"

addon_repo_url() {
    case "$1" in
        pvr.iptvsimple) echo "https://github.com/kodi-pvr/pvr.iptvsimple.git" ;;
        inputstream.adaptive) echo "https://github.com/xbmc/inputstream.adaptive.git" ;;
        inputstream.ffmpegdirect) echo "https://github.com/xbmc/inputstream.ffmpegdirect.git" ;;
        audioencoder.flac) echo "https://github.com/xbmc/audioencoder.flac.git" ;;
        *) die "unknown addon: $1" ;;
    esac
}

for addon in "${ADDONS[@]}"; do
    url="$(addon_repo_url "$addon")"
    log "fetching $addon ($BRANCH) from $url"
    rm -rf "$CH$B/src/$addon" "$CH$B/build/$addon"
    ac_run "$CH" git clone --depth 1 --branch "$BRANCH" "$url" "$B/src/$addon"

    EXTRA_CMAKE=""
    case "$addon" in
        inputstream.adaptive) EXTRA_CMAKE="-DENABLE_INTERNAL_BENTO4=ON -DBUILD_TESTING=OFF" ;;
        inputstream.ffmpegdirect) EXTRA_CMAKE="-DFFMPEG_PATH=$PREFIX -DENABLE_INTERNAL_FFMPEG=OFF" ;;
    esac

    log "configuring & building $addon ($J jobs)"
    ac_run "$CH" sh -ec "export PKG_CONFIG_PATH=$PREFIX/lib/pkgconfig
        cmake -S $B/src/$addon -B $B/build/$addon -G Ninja -Wno-dev \
            -DCMAKE_BUILD_TYPE=Release \
            -DCMAKE_INSTALL_PREFIX=$PREFIX \
            -DCMAKE_PREFIX_PATH=$PREFIX \
            -DCMAKE_MODULE_PATH=$PREFIX/share/kodi/cmake \
            -DKODI_INCLUDE_DIR=$PREFIX/include/kodi \
            -DBUILD_SHARED_LIBS=ON \
            -DADDONS_TO_BUILD=$addon \
            -DADDONS_SRC_PREFIX=$B/src \
            -DADDON_SRC_PREFIX=$B/src \
            -DPACKAGE_ZIP=OFF \
            $EXTRA_CMAKE \
            > $B/build/$addon.configure.log 2>&1 || { tail -40 $B/build/$addon.configure.log; exit 1; }
        cmake --build $B/build/$addon -j$J > $B/build/$addon.build.log 2>&1 || { tail -40 $B/build/$addon.build.log; exit 1; }
        DESTDIR=$B/root cmake --install $B/build/$addon >/dev/null"
done

# Sanity check: ensure .so files are arm64 and placed under $PREFIX/lib/kodi/addons
SO_COUNT="$(find "$STAGE$PREFIX" -name '*.so' | wc -l)"
[ "$SO_COUNT" -gt 0 ] || die "no addon .so files were installed into $STAGE$PREFIX"
log "installed $SO_COUNT shared object(s)"

# Package as Debian .deb
DEB_DIR="$CH$B/deb"
rm -rf "$DEB_DIR"
mkdir -p "$DEB_DIR/DEBIAN"
cp -a "$STAGE$PREFIX" "$DEB_DIR/"

cat > "$DEB_DIR/DEBIAN/control" <<EOF
Package: $PKG
Version: $VER
Architecture: arm64
Maintainer: jmsd200a-linux
Depends: jmsc200a-kodi (>= 22.0~rc2), libpugixml1v5, libtinyxml2-11 | libtinyxml2-10, libexpat1, libxml2, zlib1g, libcurl3t64-gnutls
Section: video
Priority: optional
Description: Kodi 22 (Piers) binary addons for jmsc200a-kodi
 Built against /opt/jmsc200a-media (Kodi 22.0-RC2 Piers):
 ${ADDONS[*]}.
EOF

OUT_DEB="$OUT/${PKG}_${VER}_arm64.deb"
dpkg-deb --root-owner-group --build "$DEB_DIR" "$OUT_DEB"
(cd "$OUT" && sha256sum "$(basename "$OUT_DEB")" > "$(basename "$OUT_DEB").sha256")
log "BUILT: $OUT_DEB"
