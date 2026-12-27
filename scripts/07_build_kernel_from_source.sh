#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Build helper for compiling the JMSD200A kernel, HS200 DTB, and modules from
# source (either linux-amlogic-sc2 @ sc2-v7.3.9-v6.0, or a future Linus
# torvalds/linux tree once the SC2 patch series is rebased).
#
# Usage:
#   bash scripts/07_build_kernel_from_source.sh \
#     --linux-dir /path/to/linux --build-dir ./build-jmsd200a [--apply-patches]
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LINUX_DIR=""
BUILD_DIR="./build-jmsd200a"
APPLY_PATCHES=false
JOBS="$(nproc)"
CROSS="aarch64-linux-gnu-"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --linux-dir) LINUX_DIR="$2"; shift 2 ;;
        --build-dir) BUILD_DIR="$2"; shift 2 ;;
        --apply-patches) APPLY_PATCHES=true; shift ;;
        --jobs) JOBS="$2"; shift 2 ;;
        --cross) CROSS="$2"; shift 2 ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

[ -n "$LINUX_DIR" ] && [ -f "$LINUX_DIR/Makefile" ] || { echo "Provide --linux-dir <kernel-tree>" >&2; exit 2; }
command -v "${CROSS}gcc" >/dev/null || { echo "Missing ${CROSS}gcc (sudo apt install gcc-aarch64-linux-gnu)" >&2; exit 1; }

if [ "$APPLY_PATCHES" = true ]; then
    echo "== Applying JMSD200A DTS patches (HS200-only) =="
    git -C "$LINUX_DIR" am "$REPO_DIR"/patches/kernel/*.patch
fi

DTS="$LINUX_DIR/arch/arm64/boot/dts/amlogic/meson-sc2-s905x4-jio-jmsd200a.dts"
if [ ! -f "$DTS" ]; then
    echo "Board DTS not found in $LINUX_DIR — copying $REPO_DIR/dts/meson-sc2-s905x4-jio-jmsd200a.dts"
    cp "$REPO_DIR/dts/meson-sc2-s905x4-jio-jmsd200a.dts" "$DTS"
    grep -q "jmsd200a" "$LINUX_DIR/arch/arm64/boot/dts/amlogic/Makefile" || \
        echo "NOTE: add meson-sc2-s905x4-jio-jmsd200a.dtb to arch/arm64/boot/dts/amlogic/Makefile!"
fi

if [ ! -f "$LINUX_DIR/sound/soc/meson/g12a-tohdmitx.c" ] || ! grep -q "amlogic,sc2-tohdmitx" "$LINUX_DIR/sound/soc/meson/g12a-tohdmitx.c"; then
    echo "WARNING: $LINUX_DIR lacks amlogic,sc2-tohdmitx (bits 28 & 29 fix)."
    echo "         See docs/MAINLINE_KERNEL_ROADMAP.md for the required SC2 patch series."
fi

mkdir -p "$BUILD_DIR"
echo "== Running non-interactive olddefconfig =="
if [ ! -f "$BUILD_DIR/.config" ]; then
    make -C "$LINUX_DIR" O="$(readlink -f "$BUILD_DIR")" ARCH=arm64 CROSS_COMPILE="$CROSS" defconfig
fi
make -C "$LINUX_DIR" O="$(readlink -f "$BUILD_DIR")" ARCH=arm64 CROSS_COMPILE="$CROSS" olddefconfig

echo "== Building Image.gz, DTB, and modules (-j$JOBS) =="
make -C "$LINUX_DIR" O="$(readlink -f "$BUILD_DIR")" ARCH=arm64 CROSS_COMPILE="$CROSS" -j"$JOBS" \
    Image.gz amlogic/meson-sc2-s905x4-jio-jmsd200a.dtb modules

echo ""
echo "DONE! Outputs under $BUILD_DIR:"
echo "  $BUILD_DIR/arch/arm64/boot/Image.gz"
echo "  $BUILD_DIR/arch/arm64/boot/dts/amlogic/meson-sc2-s905x4-jio-jmsd200a.dtb"
echo "Install modules to staging dir with:"
echo "  make -C $LINUX_DIR O=$(readlink -f "$BUILD_DIR") ARCH=arm64 CROSS_COMPILE=$CROSS INSTALL_MOD_PATH=\$PWD/out/modstage modules_install"
