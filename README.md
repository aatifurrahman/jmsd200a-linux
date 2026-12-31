# jmsd200a-linux — JioSTB `JMSD200A` (`ohm` / `sc2_s905x4_ah212`)

Independent, GPL-2.0-only repository consolidating the **non-proprietary** Debian 13 (trixie) ARM64 bring-up, board Device Tree, kernel delta patches, rootfs overlays, OEM firmware induction scripts, and QEMU-chroot image builder for the **JioSTB `JMSD200A`** (Amlogic S905X4 / SC2) — booting non-destructively from USB 3.0 while keeping rooted Android (`boot_b`, `/cache/rescue_b.img`, metadata-encrypted `userdata`) **100% untouched (`RO=1`)**.

> **Zero proprietary firmware is stored in git.** Use [scripts/00_induct_oem_firmware.sh](scripts/00_induct_oem_firmware.sh) to pull your own box's Wi-Fi/BT firmware locally, and `rootfs/jmsd200a-vendorfw.py` on first boot to copy VDEC firmware read-only from Android `vendor_b`.

---

## Repository Layout
| Path | Contents |
| --- | --- |
| [dts/](dts/) | Extracted `meson-sc2-s905x4-jio-jmsd200a.dts` (`HS200`-only, `gpio-leds`, `amlogic,sc2-tohdmitx`, `usb3_pcie_phy`, `optee`, `s4-vdec`, `100–2004 MHz` OPPs) |
| [patches/kernel/](patches/kernel/) | `git format-patch` delta vs `sc2-v7.3.9-v6.0` (`0001`–`0002` DTS `HS200`, `0003`–`0004` HDMI-CEC, `0005` `sc2-v7.3.9-v6.1` MMC request timeout) |
| [prebuilt/](prebuilt/) | Gitignored local imports of verified non-proprietary `beta3`/`beta3.1` boot/VA-API binaries (tracked: `README.md` + `SHA256SUMS`; `libva-v4l2-request 1.2-5jmsc1`) |
| [rootfs/](rootfs/) | Live-verified `JMSD200A` configs + `beta3.1` imports (all wired in `scripts/02b_build_image_chroot.sh`): HDMI audio (`#!/bin/sh` + `jmsd200a-audio.service`), PipeWire passthrough, BT LDAC/SBC-XQ, `cpufreq 20ms`, opt-in `2.1 GHz` boost, `jmsd:*:power` LED hook, USB HDD `manage_shutdown=1`, Xorg `DPMS` off, `rtw88`, Mesa `26.x` pin, VA-API env, real-RPMB `tee-supplicant`, slot-aware `jmsd200a-vendorfw.py`, USB OTG gadget mode (`jmsc200a-usb-mode`), diagnostics (`jmsc200a-debug`), `media/` (Firefox RDD, `gst-av1`, Kodi session/menu, `mpv.conf`, `MEDIA.txt`), `desktop/` (`labwc` pin/keybinds, `zram`, `sleep`, `polkit`, session switch & dormant `greetd` helpers), `input/` (`0509:0113` BLE `hwdb`, NEC IR `jmsd200a.toml`, opt-in `jmsd200a-webremote.{py,service}`), browser/Widevine/BT-AAC helpers |
| [build/](build/) | Upstream `beta3`/`beta3.1` `.deb` builders (with Ubuntu 26.04 `qemu-binfmt.sh` shim): `libva-v4l2-request` (`1.2-5jmsc1`), FFmpeg `v4l2-request` (`-5jmsc1`), GStreamer 1080p HEVC fix (`patches/gst/`), Kodi 22, PipeWire BT AAC (`1.4.2-1jmsc2`), LXQt Wayland session |
| [scripts/](scripts/) | End-to-end pipeline: OEM induction (`00`), artifact build (`01`), direct USB populate (`02`), QEMU `aarch64` chroot image builder (`02b`), safe inactive-slot flasher (`03`), standalone Option B launcher (`04`), in-STB setup (`05`), Ubuntu 26.04 VA-API `.deb` builder (`06`), kernel-from-source helper (`07`), release zip builder (`08`), `opt_cpu_boost.sh` |
| [tools/mkbootv2.py](tools/mkbootv2.py) | Standalone `ANDROID! v2` boot image & `cpio.gz` packer |
| [docs/](docs/) | [HARDWARE_MATRIX.md](docs/HARDWARE_MATRIX.md), [QUIRKS_AND_SAFETY.md](docs/QUIRKS_AND_SAFETY.md), [MAINLINE_KERNEL_ROADMAP.md](docs/MAINLINE_KERNEL_ROADMAP.md) |

---

## Quick Start (Current Prebuilt `beta3` Flow)

### 1. Induct OEM wireless firmware locally (never committed)
```bash
# Option A: from your unit's Phase 1 backup folder
bash scripts/00_induct_oem_firmware.sh --from-backup /path/to/unit-backup/firmware --out ./firmware

# Option B: pull directly from rooted Android over ADB
bash scripts/00_induct_oem_firmware.sh --from-adb <STB_IP> --out ./firmware
```

### 2. Build the Debian 13 ARM64 ext4 image via QEMU chroot (Ubuntu 26.04)
```bash
sudo apt install qemu-user qemu-user-binfmt e2fsprogs openssl
sudo bash scripts/02b_build_image_chroot.sh \
  --artifacts ./prebuilt --out ./out/jmsd-root-b3.img \
  --size 5G --user <username> --de lxqt --browser --mesa-backports --autologin \
  --fw-dir ./firmware
```
Includes **`Mesa 26.1.6`**, **`mpv` + `vainfo` + `jmsc200a-libva-v4l2-request`**, **`gstreamer1.0-{x,gl,plugins-base-apps,bad}`**, **`PipeWire`**, **`LXQt` + `origami-dark`**, **`DPMS` off**, **`jmsd200a-audio.service`**, **`cpufreq 20ms`**, **BT LDAC/SBC-XQ**, **LED hook**, and **real-RPMB `tee-supplicant`**.

### 3. Write once to USB 3.0 drive / HDD partition (never the whole disk!)
```bash
sudo dd if=out/jmsd-root-b3.img of=/dev/sdX1 bs=4M conv=fsync status=progress
sudo e2fsck -fy /dev/sdX1 && sudo resize2fs /dev/sdX1
```

### 4. Flash inactive boot slot only (`boot_a` when Android runs on `_b`)
```bash
bash scripts/03_flash_boot_a.sh --stb-ip <STB_IP> --artifacts ./prebuilt
bash scripts/03_flash_boot_a.sh --stb-ip <STB_IP> --artifacts ./prebuilt --yes
```

### 5. Boot Option B (one-shot; `sudo reboot` always returns to Android)
```bash
python3 scripts/04_boot_usb_oneshot.py --stb-ip <STB_IP> --uuid "$(cat out/jmsd-root-b3.img.uuid)"
```

### 6. First boot inside Debian — induct VDEC firmware RO from `vendor_b` (LP slot 1)
```bash
sudo /usr/local/sbin/jmsd200a-vendorfw --super /dev/super && sudo systemctl restart jmsc200a-vdec
vainfo
```

---

## Unified Guided Installer (`./install.sh`)

Run [install.sh](install.sh) with **no arguments** for the interactive menu, or run the full `beta3.1` Desktop pipeline directly (recommended — avoids the LXQt Wayland taskbar glitches caused by incomplete `lxqt-core` / unpatched `Mesa` + `labwc`):

```bash
# 1. Extract verified beta3.1 Desktop artifacts (Mesa jmsc1, labwc jmsc2, Kodi 22, greetd, FW 0xb5d66dcb)
./install.sh --build-artifacts

# 2. Build ready-to-flash Debian 13 USB ext4 image (auto-detects prebuilt Desktop mode)
#    Or add --personal (enables --with-bt-aac, --kanshi-1080p, --enable-webremote, host TZ, ~/.ssh/id_ed25519.pub)
#    Extra flags: --tz <Zone> --ssh-key <pub> --archive-uuid <UUID> --with-bt-aac --kanshi-1080p --enable-webremote
./install.sh --build-image --user <username> --bt-fw-dir /path/to/unit-backup/firmware

# 3. Safely write image to a USB PARTITION (refuses whole disks, eMMC, and mounted targets)
./install.sh --write-usb --img ./out/jmsd-root-b3.1.img --dev /dev/sdX1

# 4. Pre-flight check, backup, flash inactive boot_a, and boot Option B
./install.sh --check --stb-ip <STB_IP>
./install.sh --backup --stb-ip <STB_IP> --out ./bk
./install.sh --flash-boot --stb-ip <STB_IP> [--yes]
./install.sh --boot-usb --stb-ip <STB_IP> --uuid <UUID> --extra-args "usb-storage.quirks=0bc2:2312:u"

# Utilities
./install.sh --verify                              # check SHA256SUMS
./install.sh --dmesg --stb-ip <STB_IP>             # read DMESG-ML (+56M) & crumb (+60M)
./install.sh --restore-android-env --stb-ip <STB_IP>
```

Build a self-contained, non-proprietary release installer zip (`out/jmsd200a-linux-<VERSION>.zip` + `.sha256`):
```bash
python3 scripts/08_build_release_zip.py         # full release zip (includes rootfs & modules)
python3 scripts/08_build_release_zip.py --lite  # small boot+tools+source zip
```
`08_build_release_zip.py` verifies `prebuilt/SHA256SUMS`, blocks any proprietary/personal filenames (`rtl8822*`, `rtw8822*`, `video_ucode*`, `*.ta`, `jmsd-root-*.img`), and generates an internal `SHA256SUMS` covering every file in the archive.

---

## Building the Kernel From Source Next Time
See [docs/MAINLINE_KERNEL_ROADMAP.md](docs/MAINLINE_KERNEL_ROADMAP.md) and [scripts/07_build_kernel_from_source.sh](scripts/07_build_kernel_from_source.sh) for applying [patches/kernel/](patches/kernel/) onto `linux-amlogic-sc2` (`sc2-v7.3.9-v6.0`) or preparing the rebase onto Linus' `torvalds/linux`.
