#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Unified guided & scriptable installer for jmsd200a-linux (Option B USB 3.0
# dual-boot for JioSTB JMSD200A — Android boot_b and userdata stay untouched).
#
# Run without arguments for the interactive menu, or pass a subcommand:
#   ./install.sh --verify
#   ./install.sh --check --stb-ip <IP>
#   ./install.sh --backup --stb-ip <IP> --out <dir> [--skip-super]
#   ./install.sh --build-artifacts [--zip <path>] [--out ./out]
#   ./install.sh --build-image [--artifacts <dir>] [--img ./out/jmsd-root-b3.1.img]
#                [--size 6G] [--user <name>] [--dm auto|greetd|lightdm]
#                [--desktop-mode auto|prebuilt|full] [--fw-dir <dir>]
#                [--bt-fw-dir <dir>] [--extra-debs <dir>] [--with-bt-aac] [--realtek-fw]
#                [--tz Asia/Kolkata] [--enable-webremote] [--kanshi-1080p] [--archive-uuid <UUID>]
#                [--ssh-key ~/.ssh/id_ed25519.pub] [--personal]
#   ./install.sh --write-usb --img <path> --dev /dev/sdXN [--yes]
#   ./install.sh --flash-boot --stb-ip <IP> [--yes]
#   ./install.sh --boot-usb --stb-ip <IP> --uuid <UUID> [--extra-args "..."] [--dry-run]
#   ./install.sh --dmesg --stb-ip <IP>
#   ./install.sh --restore-android-env --stb-ip <IP>
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODE=""
STB_IP=""
OUT_DIR=""
IMG_PATH=""
USB_DEV=""
USB_UUID=""
EXTRA_ARGS=""
ARTIFACTS_DIR=""
ZIP_PATH=""
IMG_SIZE="6G"
IMG_USER="${SUDO_USER:-$USER}"
DM_MODE="auto"
DESKTOP_MODE="auto"
FW_DIR=""
BT_FW_DIR=""
EXTRA_DEBS=""
WITH_BT_AAC=false
REALTEK_FW=false
TZ_NAME=""
ARCHIVE_UUID=""
ENABLE_WEBREMOTE=false
KANSHI_1080P=false
SSH_KEY_FILE=""
PERSONAL_PRESET=false
YES_FLAG=false
DRY_RUN=false
SKIP_SUPER=false

usage() {
    sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --verify) MODE="verify"; shift ;;
        --check) MODE="check"; shift ;;
        --backup) MODE="backup"; shift ;;
        --build-artifacts) MODE="build-artifacts"; shift ;;
        --build-image) MODE="build-image"; shift ;;
        --write-usb) MODE="write-usb"; shift ;;
        --flash-boot) MODE="flash-boot"; shift ;;
        --boot-usb) MODE="boot-usb"; shift ;;
        --dmesg) MODE="dmesg"; shift ;;
        --restore-android-env) MODE="restore-env"; shift ;;
        --stb-ip) STB_IP="$2"; shift 2 ;;
        --out) OUT_DIR="$2"; shift 2 ;;
        --img) IMG_PATH="$2"; shift 2 ;;
        --dev) USB_DEV="$2"; shift 2 ;;
        --uuid) USB_UUID="$2"; shift 2 ;;
        --extra-args) EXTRA_ARGS="$2"; shift 2 ;;
        --artifacts) ARTIFACTS_DIR="$2"; shift 2 ;;
        --zip) ZIP_PATH="$2"; shift 2 ;;
        --size) IMG_SIZE="$2"; shift 2 ;;
        --user) IMG_USER="$2"; shift 2 ;;
        --dm) DM_MODE="$2"; shift 2 ;;
        --desktop-mode) DESKTOP_MODE="$2"; shift 2 ;;
        --fw-dir) FW_DIR="$2"; shift 2 ;;
        --bt-fw-dir) BT_FW_DIR="$2"; shift 2 ;;
        --extra-debs) EXTRA_DEBS="$2"; shift 2 ;;
        --with-bt-aac) WITH_BT_AAC=true; shift ;;
        --realtek-fw) REALTEK_FW=true; shift ;;
        --tz) TZ_NAME="$2"; shift 2 ;;
        --archive-uuid) ARCHIVE_UUID="$2"; shift 2 ;;
        --enable-webremote) ENABLE_WEBREMOTE=true; shift ;;
        --kanshi-1080p) KANSHI_1080P=true; shift ;;
        --ssh-key) SSH_KEY_FILE="$2"; shift 2 ;;
        --personal) PERSONAL_PRESET=true; shift ;;
        --yes) YES_FLAG=true; shift ;;
        --dry-run) DRY_RUN=true; shift ;;
        --skip-super) SKIP_SUPER=true; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

find_artifacts_dir() {
    if [ -n "$ARTIFACTS_DIR" ]; then
        [ -d "$ARTIFACTS_DIR" ] && { echo "$ARTIFACTS_DIR"; return 0; }
        return 1
    fi
    for d in "$ROOT_DIR/out" "$ROOT_DIR/images" "$ROOT_DIR/prebuilt"; do
        [ -f "$d/boot-ml-usb-b3.img" ] && { echo "$d"; return 0; }
    done
    return 1
}

find_rootfs_artifacts_dir() {
    if [ -n "$ARTIFACTS_DIR" ]; then
        [ -f "$ARTIFACTS_DIR/main-rootfs.tar.gz" ] && { echo "$ARTIFACTS_DIR"; return 0; }
        return 1
    fi
    for d in "$ROOT_DIR/out" "$ROOT_DIR/payload" "$ROOT_DIR/prebuilt"; do
        [ -f "$d/main-rootfs.tar.gz" ] && [ -f "$d/tee-supplicant" ] && { echo "$d"; return 0; }
    done
    return 1
}

find_env_tool() {
    for p in "$ROOT_DIR/out/jmsc200a-env" "$ROOT_DIR/box/jmsc200a-env" "$ROOT_DIR/prebuilt/jmsc200a-env"; do
        [ -f "$p" ] && { echo "$p"; return 0; }
    done
    return 1
}

push_box_tools() {
    local serial="$1"
    local envtool
    envtool="$(find_env_tool)" || { echo "Missing jmsc200a-env (check box/, out/, or prebuilt/)" >&2; exit 1; }
    adb connect "$serial" >/dev/null 2>&1 || true
    adb -s "$serial" shell "rm -rf /data/local/tmp/jmsd200a && mkdir -p /data/local/tmp/jmsd200a"
    adb -s "$serial" push "$ROOT_DIR/box/slot.sh" "$ROOT_DIR/box/check.sh" "$ROOT_DIR/box/backup.sh" "$ROOT_DIR/box/restore-env-stock.sh" "$envtool" /data/local/tmp/jmsd200a/ >/dev/null
    adb -s "$serial" shell "chmod 755 /data/local/tmp/jmsd200a/*"
}

run_interactive() {
    cat <<'MENU'
=============================================================
  JMSD200A Linux Installer (Option B USB 3.0 Dual-Boot)
  Keeps Android boot_b & encrypted userdata untouched
=============================================================
  1) Verify local artifact checksums
  2) Build beta3.1 Desktop artifacts (from local upstream ZIP)
  3) Build ready-to-flash Debian 13 USB ext4 image (QEMU chroot)
  4) Write ext4 image safely to a USB partition (/dev/sdXN)
  5) Pre-flight check STB (read-only over ADB)
  6) Backup STB partitions (double SHA-256 verified)
  7) Flash inactive boot_a (USB kernel + HS200 DTB)
  8) Boot Linux one-shot (Option B)
  9) Read DMESG-ML / initrd logs from boot_a
 10) Restore Android default bootcmd
  q) Quit
MENU
    read -r -p "Choose an option: " choice
    case "$choice" in
        1) MODE="verify" ;;
        2)
            MODE="build-artifacts"
            read -r -p "Upstream ZIP (blank = auto-detect beta3.1 Desktop): " ZIP_PATH
            read -r -p "Output dir [./out]: " OUT_DIR
            OUT_DIR="${OUT_DIR:-$ROOT_DIR/out}"
            ;;
        3)
            MODE="build-image"
            read -r -p "Artifacts dir [auto]: " ARTIFACTS_DIR
            read -r -p "Output image [./out/jmsd-root-b3.1.img]: " IMG_PATH
            IMG_PATH="${IMG_PATH:-$ROOT_DIR/out/jmsd-root-b3.1.img}"
            read -r -p "Image size [6G]: " tmp_sz
            IMG_SIZE="${tmp_sz:-6G}"
            read -r -p "Linux username [$IMG_USER]: " tmp_u
            IMG_USER="${tmp_u:-$IMG_USER}"
            read -r -p "Unit BT firmware dir (optional, blank to skip): " BT_FW_DIR
            ;;
        4)
            MODE="write-usb"
            lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS,MODEL
            read -r -p "Source ext4 image [./out/jmsd-root-b3.1.img]: " IMG_PATH
            IMG_PATH="${IMG_PATH:-$ROOT_DIR/out/jmsd-root-b3.1.img}"
            read -r -p "Target USB PARTITION (e.g. /dev/sdb1 — NEVER whole disk!): " USB_DEV
            ;;
        5) MODE="check"; read -r -p "STB IP: " STB_IP ;;
        6)
            MODE="backup"
            read -r -p "STB IP: " STB_IP
            read -r -p "Backup output dir [./stb-backup]: " OUT_DIR
            OUT_DIR="${OUT_DIR:-./stb-backup}"
            ;;
        7) MODE="flash-boot"; read -r -p "STB IP: " STB_IP ;;
        8)
            MODE="boot-usb"
            read -r -p "STB IP: " STB_IP
            read -r -p "USB root ext4 UUID: " USB_UUID
            read -r -p "Extra kernel args [usb-storage.quirks=0bc2:2312:u]: " EXTRA_ARGS
            ;;
        9) MODE="dmesg"; read -r -p "STB IP: " STB_IP ;;
        10) MODE="restore-env"; read -r -p "STB IP: " STB_IP ;;
        q|Q) exit 0 ;;
        *) echo "Invalid choice." >&2; exit 2 ;;
    esac
}

[ -n "$MODE" ] || run_interactive

case "$MODE" in
verify)
    if [ -f "$ROOT_DIR/SHA256SUMS" ]; then
        (cd "$ROOT_DIR" && sha256sum -c SHA256SUMS)
    elif [ -f "$ROOT_DIR/prebuilt/SHA256SUMS" ]; then
        (cd "$ROOT_DIR/prebuilt" && sha256sum -c SHA256SUMS)
    else
        echo "No SHA256SUMS found." >&2; exit 1
    fi
    ;;
build-artifacts)
    OUT_DIR="${OUT_DIR:-$ROOT_DIR/out}"
    ARGS=(--desktop --out "$OUT_DIR")
    [ -n "$ZIP_PATH" ] && ARGS+=(--zip "$ZIP_PATH")
    python3 "$ROOT_DIR/scripts/01_build_artifacts.py" "${ARGS[@]}"
    ;;
build-image)
    ART="$(find_rootfs_artifacts_dir)" || {
        echo "Missing main-rootfs.tar.gz / tee-supplicant. Run: ./install.sh --build-artifacts" >&2
        exit 1
    }
    IMG_PATH="${IMG_PATH:-$ROOT_DIR/out/jmsd-root-b3.1.img}"
    ARGS=(
        --artifacts "$ART"
        --out "$IMG_PATH"
        --size "$IMG_SIZE"
        --user "$IMG_USER"
        --dm "$DM_MODE"
        --desktop-mode "$DESKTOP_MODE"
        --autologin
        --mesa-backports
    )
    if [ "$PERSONAL_PRESET" = true ]; then
        WITH_BT_AAC=true
        KANSHI_1080P=true
        ENABLE_WEBREMOTE=true
        if [ -z "$TZ_NAME" ]; then
            if [ -f /etc/timezone ]; then
                TZ_NAME="$(tr -d '[:space:]' < /etc/timezone)"
            elif [ -L /etc/localtime ]; then
                TZ_NAME="$(readlink /etc/localtime | sed 's|.*/zoneinfo/||')"
            fi
        fi
        if [ -z "$SSH_KEY_FILE" ] && [ -f "$HOME/.ssh/id_ed25519.pub" ]; then
            SSH_KEY_FILE="$HOME/.ssh/id_ed25519.pub"
        fi
    fi
    [ -n "$FW_DIR" ] && ARGS+=(--fw-dir "$FW_DIR")
    [ -n "$BT_FW_DIR" ] && ARGS+=(--bt-fw-dir "$BT_FW_DIR")
    [ -n "$EXTRA_DEBS" ] && ARGS+=(--extra-debs "$EXTRA_DEBS")
    [ "$WITH_BT_AAC" = true ] && ARGS+=(--with-bt-aac)
    [ "$REALTEK_FW" = true ] && ARGS+=(--realtek-fw)
    [ -n "$TZ_NAME" ] && ARGS+=(--tz "$TZ_NAME")
    [ -n "$ARCHIVE_UUID" ] && ARGS+=(--archive-uuid "$ARCHIVE_UUID")
    [ "$ENABLE_WEBREMOTE" = true ] && ARGS+=(--enable-webremote)
    [ "$KANSHI_1080P" = true ] && ARGS+=(--kanshi-1080p)
    [ -n "$SSH_KEY_FILE" ] && ARGS+=(--ssh-key "$SSH_KEY_FILE")
    echo "Building image using artifacts in $ART ..."
    if [ "$(id -u)" = 0 ]; then
        bash "$ROOT_DIR/scripts/02b_build_image_chroot.sh" "${ARGS[@]}"
    else
        sudo bash "$ROOT_DIR/scripts/02b_build_image_chroot.sh" "${ARGS[@]}"
    fi
    ;;
write-usb)
    [ -n "$IMG_PATH" ] && [ -n "$USB_DEV" ] || { echo "Provide --img <path> --dev /dev/sdXN" >&2; exit 2; }
    [ -f "$IMG_PATH" ] || { echo "Missing image: $IMG_PATH" >&2; exit 1; }
    [ -b "$USB_DEV" ] || { echo "Not a block device: $USB_DEV" >&2; exit 1; }
    case "$USB_DEV" in
        /dev/mmcblk0*) echo "ABORT: refusing internal eMMC device $USB_DEV" >&2; exit 1 ;;
        /dev/sd[a-z]|/dev/nvme[0-9]n[0-9]) echo "ABORT: $USB_DEV is a whole disk! Pass a PARTITION (e.g. /dev/sdb1)." >&2; exit 1 ;;
    esac
    PART_TYPE="$(lsblk -no TYPE "$USB_DEV" 2>/dev/null | head -n 1 || true)"
    [ "$PART_TYPE" = "part" ] || { echo "ABORT: $USB_DEV has TYPE='$PART_TYPE' (expected 'part')." >&2; exit 1; }
    if findmnt -rn -S "$USB_DEV" >/dev/null 2>&1; then
        echo "ABORT: $USB_DEV is currently mounted! Unmount it first (e.g. udisksctl unmount -b $USB_DEV)." >&2
        exit 1
    fi
    echo "Target partition:"
    lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,UUID,MODEL "$USB_DEV"
    if [ "$YES_FLAG" != true ]; then
        read -r -p "This OVERWRITES $USB_DEV with $IMG_PATH. Type YES to continue: " confirm
        [ "$confirm" = "YES" ] || { echo "Aborted."; exit 1; }
    fi
    if [ "$(id -u)" = 0 ]; then
        dd if="$IMG_PATH" of="$USB_DEV" bs=4M conv=fsync status=progress
        e2fsck -fy "$USB_DEV"
        resize2fs "$USB_DEV"
        NEW_UUID="$(blkid -s UUID -o value "$USB_DEV")"
    else
        sudo dd if="$IMG_PATH" of="$USB_DEV" bs=4M conv=fsync status=progress
        sudo e2fsck -fy "$USB_DEV"
        sudo resize2fs "$USB_DEV"
        NEW_UUID="$(sudo blkid -s UUID -o value "$USB_DEV")"
    fi
    echo ""
    echo "USB PARTITION READY: $USB_DEV (UUID=$NEW_UUID)"
    echo "Next step:"
    echo "  ./install.sh --boot-usb --stb-ip <STB_IP> --uuid $NEW_UUID --extra-args \"usb-storage.quirks=0bc2:2312:u\""
    ;;
check)
    [ -n "$STB_IP" ] || { echo "Provide --stb-ip <IP>" >&2; exit 2; }
    SERIAL="${STB_IP}:5555"
    push_box_tools "$SERIAL"
    adb -s "$SERIAL" shell "su -c 'sh /data/local/tmp/jmsd200a/check.sh /data/local/tmp/jmsd200a'"
    ;;
backup)
    [ -n "$STB_IP" ] && [ -n "$OUT_DIR" ] || { echo "Provide --stb-ip <IP> --out <dir>" >&2; exit 2; }
    SERIAL="${STB_IP}:5555"
    push_box_tools "$SERIAL"
    EXTRA=""
    [ "$SKIP_SUPER" = true ] && EXTRA="--skip-super"
    adb -s "$SERIAL" shell "su -c 'sh /data/local/tmp/jmsd200a/backup.sh /data/local/tmp/jmsd200a $EXTRA'"
    mkdir -p "$OUT_DIR"
    echo "Pulling verified backup to $OUT_DIR ..."
    adb -s "$SERIAL" pull /data/local/tmp/jmsd200a/backup/. "$OUT_DIR/"
    adb -s "$SERIAL" shell "su -c 'rm -rf /data/local/tmp/jmsd200a/backup'"
    (cd "$OUT_DIR" && sha256sum -c SHA256SUMS)
    echo "BACKUP PULLED & VERIFIED: $OUT_DIR"
    ;;
dmesg)
    [ -n "$STB_IP" ] || { echo "Provide --stb-ip <IP>" >&2; exit 2; }
    SERIAL="${STB_IP}:5555"
    push_box_tools "$SERIAL"
    adb -s "$SERIAL" shell "su -c 'sh /data/local/tmp/jmsd200a/restore-env-stock.sh /data/local/tmp/jmsd200a dmesg'"
    ;;
restore-env)
    [ -n "$STB_IP" ] || { echo "Provide --stb-ip <IP>" >&2; exit 2; }
    SERIAL="${STB_IP}:5555"
    push_box_tools "$SERIAL"
    adb -s "$SERIAL" shell "su -c 'sh /data/local/tmp/jmsd200a/restore-env-stock.sh /data/local/tmp/jmsd200a reset'"
    ;;
flash-boot)
    [ -n "$STB_IP" ] || { echo "Provide --stb-ip <IP>" >&2; exit 2; }
    ART="$(find_artifacts_dir)" || { echo "Missing boot-ml-usb-b3.img (check out/, images/, or prebuilt/)" >&2; exit 1; }
    STAGE_DIR="$(mktemp -d /tmp/jmsd_flash_stage.XXXXXX)"
    trap 'rm -rf "$STAGE_DIR"' EXIT
    cp "$ART/boot-ml-usb-b3.img" "$STAGE_DIR/"
    if [ -f "$ROOT_DIR/prebuilt/jmsd200a-b3-hs200.dtb" ]; then
        echo "Using CEC-enabled DTB: $ROOT_DIR/prebuilt/jmsd200a-b3-hs200.dtb"
        cp "$ROOT_DIR/prebuilt/jmsd200a-b3-hs200.dtb" "$STAGE_DIR/jmsd200a-b3-hs200.dtb"
    else
        cp "$ART/jmsd200a-b3-hs200.dtb" "$STAGE_DIR/"
    fi
    ARGS=(--stb-ip "$STB_IP" --artifacts "$STAGE_DIR")
    [ "$YES_FLAG" = true ] && ARGS+=(--yes)
    bash "$ROOT_DIR/scripts/03_flash_boot_a.sh" "${ARGS[@]}"
    ;;
boot-usb)
    [ -n "$STB_IP" ] && [ -n "$USB_UUID" ] || { echo "Provide --stb-ip <IP> --uuid <UUID>" >&2; exit 2; }
    ENVTOOL="$(find_env_tool)" || { echo "Missing jmsc200a-env" >&2; exit 1; }
    ARGS=(--stb-ip "$STB_IP" --uuid "$USB_UUID" --env-tool "$ENVTOOL")
    [ -n "$EXTRA_ARGS" ] && ARGS+=(--extra-args "$EXTRA_ARGS")
    [ "$DRY_RUN" = true ] && ARGS+=(--dry-run)
    python3 "$ROOT_DIR/scripts/04_boot_usb_oneshot.py" "${ARGS[@]}"
    ;;
esac
