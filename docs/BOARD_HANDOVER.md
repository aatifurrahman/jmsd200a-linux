# JioSTB `JMSD200A` Complete Technical Handover & Research Dossier

> **Purpose:** Self-contained, zero-assumption technical handover for an external agent researching mainline Linux (`torvalds/linux`), U-Boot, HDMI-CEC, hardware media, or Android compatibility on the **Jio `JMSD200A`** set-top box. All personal identifiers (serial numbers, MAC addresses, device IDs, filesystem UUIDs, Wi-Fi SSIDs, passwords, and personal media paths) have been intentionally redacted.

---

## 1. Hardware Identification & Board Spec

| Component | Exact Value / Detail |
| --- | --- |
| **Model / Board** | Jio **`JMSD200A`** (`ohm`, `sc2_s905x4_ah212`, `hw_name=V06`) |
| **SoC** | **Amlogic S905X4 (`SC2`)**, 4× ARM Cortex-A55, boots at **EL2** (`/dev/kvm` available), `speed bin 0` |
| **RAM** | **2 GiB** physical (`0x00000000`, size `0x80000000`, ~`1.9 GiB` usable in Linux) |
| **eMMC (`mmcblk0`)** | **`BJTD4R`** `29.1 GiB` (`61,071,360` sectors total), 8-bit, `1.80 V`, `boot0` `4 MiB`, `boot1` `4 MiB`, `rpmb` `4 MiB` (`/dev/mmcblk0rpmb`). **Must run `HS200` (`200 MHz`) — `mmc-hs400-1_8v` hangs on `dump_dmesg` writes.** |
| **Partition Table** | **No GPT or MBR.** Uses Amlogic proprietary `mpt` table stored inside `reserved` (`@ 36864K`, size `65536K`). Zero unallocated trailing space. |
| **GPU** | ARM **Mali-G31 MP2** (Bifrost, Panfrost `1.7.0`) |
| **VPU / VDEC** | `fe320000.video-codec` (`aml-vdec-drv`, `/dev/video1`, `/dev/media0`, `512 MiB` CMA) — H.264, HEVC/HEVC10, VP9/VP9-2, AV1, MPEG-2 |
| **Display** | `hdmi-tx@300000` (`amlogic,meson-sc2-dw-hdmi`, SPI `204`), `GPIOH_0`/`GPIOH_1` DDC, `GPIOH_2` HPD, `1920x1080@60` tested |
| **HDMI Audio** | `amlogic,axg-sound-card` (`JMSD200A`), `frddr_a/b/c` → `tdmif_b` → `tdmout_b` → `tohdmitx` (**SC2 fix: BCLK bit 28, data bit 29**, not bit 31) |
| **HDMI-CEC** | **Working** — `/dev/cec0` (`fe044000.cec`, `ao-cec-g12a-sc2`, offset `+0x38`, `GPIOH_3` func 5 `cec_b`, SPI `180`, `pclk=166.67 MHz`, `core=32768 Hz`, `rise_del=8`). Physical address `2.0.0.0`, `36 ms` RTT, `cec-compliance -d0`: `1/1 OK` |
| **Ethernet (`end0`)** | `fdc00000.ethernet` (`meson8b-dwmac`), internal EPHY (`rmii`, `10/100 Mbps`) |
| **Wi-Fi / BT Combo** | **Realtek `RTL8822CS`** — Wi-Fi on SDIO (`mmc2`, `4-bit`, `SDR104`, `rtw88_8822cs`, `wifi32k` on `pwm_ef` @ `32768 Hz`, reset `GPIOX_6` active-low); BT 5.1 on `uart_e` (H5, RTS/CTS, `realtek,rtl8822cs-bt`, enable `GPIOX_17`, host-wake `GPIOX_19`) |
| **USB** | `dwc3-meson-g12a` @ `fe03a000`, `xhci-hcd` @ `fde00000`: 2× USB 2.0 host ports (`480M`), 1× USB 3.0 SuperSpeed host port (`5000M`). `usb2_phy1` supports `dwc2` gadget mode (default `dr_mode = "host"`). |
| **IR Receiver** | `GPIOD_5` (func 1), `meson-ir` (`rc0`). (`/dev/lirc0` absent on `beta3` kernel because `CONFIG_LIRC` is unset.) |
| **Front-Panel LEDs** | **Active-low** (different from `JMSC200A`):<br>- `jmsd:green:power`: `GPIOD_11` `GPIO_ACTIVE_LOW` (default `on`, trigger `default-on`)<br>- `jmsd:red:power`: `GPIOZ_9` `GPIO_ACTIVE_LOW` (default `off`, trigger `rc-feedback`) |
| **Reset Pinhole** | `GPIOE_2` `GPIO_ACTIVE_HIGH` (`gpio-keys-polled`, `100 ms`, `KEY_RESTART`) |
| **UART Console** | `uart_b` (`ttyS0`, `fe07a000`, `921600n8`); `uart_e` (`ttyS1`, `fe080000`) used for BT |
| **CPU Voltage / Clock** | `vddcpu` `pwm-regulator` on `pwm_ij` ch 1 (`689–1049 mV`); `amlogic-sc2-cpufreq` speed bin `0`, 13 OPPs `100–2004 MHz` (+ opt-in `2100 MHz` turbo at `1049 mV`, disabled by default) |
| **OP-TEE / Secure World** | `optee: rev 3.8`, `secmon@5000000` (`0x4800000`, `no-map`), requires **`RPMB_EMU=OFF`** `tee-supplicant` |
| **Boot Logo / ramoops** | `uboot_logo@300000` (`0x600000`, `no-map`), `ramoops@9800000` (`0x100000`) |

### Important Differences vs `JMSC200A` (and `JHSC200`/`JHSD200`)
- **`JMSC200A`** (often confused with `JMSD200A`): different Wi-Fi/BT (`RTL88x2ES` in some builds vs `RTL8822CS`), different LED polarity, different `vendor_boot`/`boot` builds, and upstream `jmsc200a-vendorfw` only scans LP metadata slot 0 (`JMSD200A` active `vendor_b` is in **slot 1**).
- **`JHSC200` / `JHSD200` (`franklin`):** completely different board family/OS (AOSP 17 `JIOSTB-Android-17-Ported` checks model + signed board files — **incompatible with `JMSD200A`**).

---

## 2. Bootloader (U-Boot), `env`, and Recovery Quirks

### U-Boot & Verified Boot Metadata (from stock Android `/proc/cmdline`)
- **Vendor bootloader version:** `01.01.241220.210732` (Amlogic vendor U-Boot)
- **Active Android slot:** `_b` (`androidboot.slot_suffix=_b`, `androidboot.force_normal_boot=1`)
- **Bootloader lock var:** `lock=10100000` (unlocked; `androidboot.vbmeta.device_state=unlocked`, `androidboot.verifiedbootstate=orange`, `avb_version=1.1`)
- **Key env variables:**
  - `loadaddr_kernel=0x3080000`
  - `dtb_mem_addr=0x1000000`
  - Stock default: `bootcmd=run storeboot`
  - Required stock vars preserved: `storeboot`, `common_dtb_load`, `storeargs`
- **Dual-copy `env` partition (`/dev/block/by-name/env`, `8 MiB`):**
  - Copy 0 @ `0x0` (`64 KiB`, CRC32-LE over bytes `4..0x10000`)
  - Copy 1 @ `0x10000` (`64 KiB`, identical copy)
  - Written and validated exclusively via upstream CRC32-verified `jmsc200a-env` (`set`/`write`/`check`).

### Option B One-Shot Dual-Boot Mechanism (`scripts/04_boot_usb_oneshot.py`)
Android remains the permanent default (`boot_b` untouched). Every Linux boot is **armed once** in `env` from rooted Android:
1. Reads live `8 MiB` `env`, verifies CRC32, `lock=10100000`, `active_slot` (`_b` → target `boot_a`), `loadaddr_kernel=0x3080000`, `dtb_mem_addr=0x1000000`.
2. Builds `blkdevparts=mmcblk0:...` marking **every partition except inactive target `boot_a` as `ro`**.
3. Arms `linux_usb_cmd`:
   - **First instruction:** `setenv bootcmd run storeboot; saveenv;` — restores Android default *before* `bootm`, so **any reboot or power-cycle automatically returns to Android**.
   - Loads DTB from `boot_a` @ `+0x3000000` (`48 MiB`, max `256 KiB`) into `0x1000000`.
   - Loads `ANDROID! v2` kernel+initrd from `boot_a` @ `+0x0` (max `24 MiB`) into `0x3080000`.
   - Sets `bootargs`: `console=ttyS0,921600n8 console=tty0 rw panic=10 loglevel=7 clk_ignore_unused pd_ignore_unused coherent_pool=2M jkernel=mainline jboot=boot_a jroot_uuid=<ROOT_UUID> [extra_args] ${ml_usb_parts} mac=${mac}`.
   - Boots via `bootm ${loadaddr_kernel}`; falls back to `run common_dtb_load; run storeargs; run storeboot` on read failure.

### `boot_a` Flash Layout (`64 MiB` total, inactive target slot)
| Offset | Size | Contents |
| --- | --- | --- |
| `+0x0000000` (`0 MiB`) | `~11.6 MiB` | `boot-ml-usb-b3.img` (`ANDROID! v2`: gzip kernel `Image` + `initrd-usb` w/ 5 `.ko` modules) |
| `+0x3000000` (`48 MiB`) | `~42 KiB` | `jmsd200a-b3-hs200.dtb` (compiled DTS + 16 KiB tail pad, `HS200` only) |
| `+0x3800000` (`56 MiB`) | `1 MiB` | `DMESG-ML` ring buffer written by `initrd-usb` on failure/tag |
| `+0x3c00000` (`60 MiB`) | `512 B` | `INITRD-USB` crumb (`start`, `usbmods`, `found`, `usb-fallback`) |

### Fastboot & Recovery Notes (Seen on Sibling Locked/Bricked Unit)
- Holding reset button while plugging power + A-to-A cable can enter **bootloader `fastboot`** (`is-userspace: no`, `product: ohm`).
- On bootloader `01.01.260928.155847` (`unlocked: no`, `secure: yes`), **all write/slot commands (`flash`, `set_active`, `oem help`, `flashing get_unlock_ability`) return `remote: 'unrecognized command'`**, and `fastboot reboot fastboot` does not bring up userspace `fastbootd` when `boot` is broken.
- Stock recovery only offers factory reset / reboot recovery.
- **Never** rely on `emmc_1.8` shorting (risks permanently killing the SoC/eMMC rail).

---

## 3. Exact eMMC Partition Map (`mmcblk0`, Linux `blkdevparts`)

Offsets and sizes verbatim from `DMESG-ML` on `JMSD200A` (in KiB; `ro` = read-only in Linux):

```text
   4096K @       0K  bootloader        (ro)
  65536K @   36864K  reserved          (ro)  <- Amlogic mpt table lives here
1572864K @  110592K  cache             (ro)  <- holds verified /cache/rescue_b.img (64 MiB)
   8192K @ 1691648K  env               (ro)  <- dual-copy 64 KiB U-Boot env (CRC32)
   2048K @ 1708032K  frp               (ro)
   8192K @ 1718272K  factory           (ro)
  24576K @ 1734656K  vendor_boot_a     (ro)
  24576K @ 1767424K  vendor_boot_b     (ro)  <- stock Android DTB source
  32768K @ 1800192K  tee               (ro)
   8192K @ 1841152K  logo              (ro)
   2048K @ 1857536K  misc              (ro)
   2048K @ 1867776K  dtbo_a            (ro)
   2048K @ 1878016K  dtbo_b            (ro)
   8192K @ 1888256K  cri_data          (ro)
  16384K @ 1904640K  param             (ro)
  16384K @ 1929216K  odm_ext_a         (ro)
  16384K @ 1953792K  odm_ext_b         (ro)
  32768K @ 1978368K  oem_a             (ro)
  32768K @ 2019328K  oem_b             (ro)
  65536K @ 2060288K  boot_a            (RW)  <- inactive target slot (Linux kernel/DTB/dmesg)
  65536K @ 2134016K  boot_b            (ro)  <- active Magisk-rooted Android slot (NEVER TOUCH)
  16384K @ 2207744K  rsv               (ro)
  16384K @ 2232320K  metadata          (ro)
   2048K @ 2256896K  vbmeta_a          (ro)
   2048K @ 2267136K  vbmeta_b          (ro)
   2048K @ 2277376K  vbmeta_system_a   (ro)
   2048K @ 2287616K  vbmeta_system_b   (ro)
2097152K @ 2297856K  super             (ro)  <- dynamic partitions (active vendor_b in LP slot 1)
26132480K @ 4403200K userdata          (ro)  <- encrypted (FBE + metadata encryption)
```

---

## 4. Current Android State

- **Active Slot:** `_b`, Android 11 (`Droidlogic/ohm/ohm`, `buildvariant=user`, `androidboot.selinux=enforcing`, `androidboot.veritymode=enforcing`, `androidboot.dynamic_partitions=true`, `rpmb_state=1x1`, `dtbo_idx=0`).
- **Root:** Magisk patched `boot_b` (active, untouched). Verified stock/rescue copy `/cache/rescue_b.img` (`67,108,864 B`).
- **Dynamic `super` (`2 GiB`):** Active `vendor_b` is in **LP metadata slot 1** (slot 0 lists `vendor_a`). Contains proprietary firmware copied read-only into Linux:
  - `video_ucode.bin` (`1,622,016 B`) → `/lib/firmware/video_ucode.bin`
  - `526fc4fc-7ee6-4a12-96e3-83da9565bce8.ta` (`71,920 B`) → `/lib/optee_armtz/`
- **Encrypted `userdata` (`~24.9 GiB`):** Metadata + FBE encrypted (`fileencryption=aes-256-xts,keydirectory=/metadata/vold/metadata_encryption,checkpoint=block`, `dm-12`). **Cannot be safely shrunk offline; keep untouched.**
- **Android stock USB behavior (key reference):** `0bc2:2312` Seagate HDD uses **`usb-storage` (BOT)**, disconnects/re-enumerates on cold spin-up, resets, and attaches cleanly as `sda` in **`5.2s`**.
- **Third-party Android ROM assessment:**
  - `JIOSTB-Android-17-Ported`: **incompatible** (`franklin` / `JHSC200`/`JHSD200`).
  - `JMSC200A-GoogleTV-OS`: base LineageOS 18.1 installer overwrites `boot_b`, `vendor_boot_b`, `vbmeta_b`, and dynamic partitions — **do not flash**. Only selected systemless Magisk modules (e.g. `jio_google_cast_privapp` pinning `MediaShell v1.68`, `jio_assistant_mic`, `jio_remote_remapper`, `jio_bt_hires_codecs`, selected parts of `jio_stb_optimize` minus `JMSC200A` props / `rtl88x2es` tweaks / `clean_logo.img`) are safe to evaluate on stock `boot_b`.

---

## 5. Current Linux State (Live-Verified)

- **Repository:** `jmsd200a-linux` (GPL-2.0-only, independent, secret-scanned, no proprietary FW committed) — branch `main` (includes `beta3.1` media/desktop imports, MMC timeout patch `0005`, `0509:0113` BLE remote fix, and desktop-mode `jmsd200a-webremote.py`).
- **Kernel:** **`7.3.9-jmsc200a-b3`** (upstream `linux-amlogic-sc2` tag `sc2-v7.3.9-v6.0`, commit `f071cbe4f` + `JMSD200A` DTS branch `jmsd200a-v7.3.9-b3` @ `05ddaf5d2`; `patches/kernel/0005` backports `sc2-v7.3.9-v6.1` MMC request timeout `ea84c2e1c`).
  - The remaining 3 `sc2-v7.3.9-v6.1` commits (`bf789bfdb`, `218d2a2c8`, `c66b5d0ec`) are eMMC-HS400-only and are intentionally not needed while `JMSD200A` stays on `HS200` + USB 3.0 rootfs.
  - `initrd-usb` embeds 5 zero-dep modules: `phy-meson-g12a-usb2.ko`, `phy-meson-g12a-usb3-pcie.ko`, `dwc3.ko`, `dwc3-meson-g12a.ko`, **`uas.ko`**.
  - Built-in verified: `CONFIG_BLK_DEV_SD=y`, `usb_storage` + `usb-storage.quirks` support.
- **Rootfs Storage (USB 3.0 HDD):** Seagate Expansion (`0bc2:2312`, `5000M` SuperSpeed):
  - `/dev/sda1` (`110 GiB` ext4, `LABEL=jmsd-root`, `/` — ~`3.7 GiB` used)
  - `/dev/sda2` (`355.8 GiB` ext4, `LABEL=Archive`, auto-mounted `/mnt/archive` with `defaults,noatime,nofail,x-gvfs-show 0 2`)
  - **CRITICAL BOOT ARG:** `--extra-args "usb-storage.quirks=0bc2:2312:u"` forces `usb-storage` (BOT) because `uas` can hang silently after `scsi 0:0:0:0: Direct-Access Seagate Expansion` on cold spin-up (timeout `31.88s` → `usb-fallback`).
- **OS / Desktop Stack:**
  - Debian 13 (`trixie`) `arm64`, **`Mesa 26.1.6-1~bpo13+1`** (`trixie-backports`)
  - **LXQt 2.1 on Wayland** via `jmsc200a-lxqt-wayland-session 0.1.1-1jmsc1` + **`labwc 0.8.3-1`** + `Xwayland :0` + `swaybg` (LightDM autologin, `user-session=lxqt-wayland`, `~/.config/lxqt/session.conf` has `compositor=labwc` to avoid first-run settings loop)
  - Display: **`wlr-randr`** forces `HDMI-A-1` to **`1920x1080@60`** (Mi TV EDID prefers `1360x768`); `swayidle` (`wlopm --off`) disabled in `~/.config/labwc/autostart` to avoid dropping TMDS/ELD; `wdisplays` (`1.1.1`) installed
  - Icons: **`papirus-icon-theme`** (`Papirus-Dark`) + **`qt6-svg-plugins`** (`libqsvgicon.so` / `libqsvg.so` — required or Qt6 SVG icons render blank)
  - Low-RAM tuning: **`471 MiB` used / `1.4 GiB` available** idle; `zram` (`zstd`, `50%` = `948 MiB`), `vm.swappiness=100`, `vm.page-cluster=0`, **`earlyoom`** (protects `init|systemd|sshd|labwc|Xwayland|lightdm|pipewire|wireplumber`), **`rtkit`**, **`udisks2` + `gvfs`**, `journald` `SystemMaxUse=50M`, **`0` failed systemd units**
- **Audio & Wireless:**
  - PipeWire + WirePlumber (`output:hdmi-stereo`), **zero `RTKit` errors**, `jmsd200a-audio.service` (`Before=display-manager.service`)
  - Bluetooth `hci0` `UP RUNNING` (`errors:0`), BlueZ5 codecs + **`jmsc200a-pipewire-bt-aac 1.4.2-1jmsc2`** (`libfdk-aac2t64 2.0.3-1`, non-free runtime dep — excluded from redistributable release zip). **BLE remote `0509:0113` fix:** replace only `/lib/firmware/rtl_bt/rtl8822cs_fw.bin` with Debian `firmware-realtek 20250410-2` (`0xb5d66dcb`) while preserving the unit's 84-byte `rtl8822cs_config.bin` (see [BLE_REMOTE_RESEARCH_HANDOFF.md](BLE_REMOTE_RESEARCH_HANDOFF.md)).
  - Wi-Fi `rtw88_8822cs` (`fw 9.9.15`, WOW `9.9.4`, `disable_lps_deep=y`), live scan verified 2.4 GHz (`260 Mbit/s`) & 5 GHz (`540 Mbit/s`) @ 100% signal (force `wpa-psk` on mixed WPA2/WPA3 APs)
- **Hardware Media / VDEC (Live-Verified Benchmarks — 1080p24 BBB, 720 frames / 30 s, AAC 6ch 48 kHz):**
  - `jmsc200a-libva-v4l2-request 1.2-5jmsc1` (declines AV1/VP9 on `aml-vdec-drv` so players cleanly use software fallback for those codecs while keeping H.264/HEVC/MPEG-2 HW accel)
  - **Private FFmpeg `armsoc-9.0.2` (`jmsc200a-ffmpeg-v4l2request ...-5jmsc1` in `/opt/jmsc200a-media`, `-hwaccel v4l2request`):** **`4.99s` (`144 fps`, `6.0x` realtime)** *(measured on `-1jmsc1`; `-5jmsc1` adds AV1/VP9 hwaccel decline patches)*
  - **GStreamer `v4l2slh264dec` (`jmsc200a-gst-v4l2codecs-fix` w/ `dpkg-divert`):** **`5.32s` (`135 fps`, `5.6x` realtime)**
  - **`mpv --hwdec=vaapi` (`opengl-glfinish=yes`):** `Using hardware decoding (vaapi)`, `AO: [pipewire] 48000Hz 5.1 6ch floatp`, `VO: [gpu] 1920x1080 vaapi[nv12]` — verified on **both X11 and Wayland (`labwc`)**, **zero Panfrost GPU faults**

### Key Artifact SHA-256 Checksums
| Artifact | SHA-256 |
| --- | --- |
| `boot-ml-usb-b3.img` | `5ff3023508aab9aa6cb7fee49eeb630cc1edaabacf03e9291852edeec7008444` |
| `jmsd200a-b3-hs200.dtb` | `55eeb77ff6dfa391bdab3cdffd318a800bcb3cbe94226940d3f97ed6769cd294` |
| `ao-cec-g12a-sc2.ko` | `2e881414d23515d79dd55ffa3e45e0034a0ed003b185e0eac6159664717bd329` |
| `modules-7.3.9-jmsc200a-b3.tar.gz` | `2c677540f178b79445bc5e6192e02c5fe7e7431922f25778513b78c7f995449f` |
| `main-rootfs.tar.gz` | `1f990d1effa4d5ca4c5635a6a75324c7cb3dd71af79b0beb66024cb4ab9414a6` |
| `tee-supplicant` (`RPMB_EMU=OFF`) | `84be080cd2a1b7d8ec9e75c18b2fa6832be893ced74fb790f8281a0a0c7da886` |
| `jmsc200a-env` | `782eda535c843648ae990dd3e6f2d768224a86f3e00296bc5dd8af5e099fed0e` |
| `jmsc200a-libva-v4l2-request_1.2-5jmsc1_arm64.deb` | `b035c3930e124a08d3054308537d1d2c96b0ca2d5ab6d6ce10f4316166260b46` |
| `jmsc200a-ffmpeg-v4l2request_9.0.2+armsocad8c2e3-5jmsc1_arm64.deb` | `6d1d7da03831fc35a0877a6380d34906fa167401f32fb57e7875f4e9bc4edae8` |
| `jmsc200a-kodi_22.0~rc2-1jmsc1_arm64.deb` | `776f3918368c7f1cb5defc1c5c4d5d0dd30453c2ce1501f4603c6719b22a3c1d` |
| `jmsc200a-gst-v4l2codecs-fix_1.26.2-3+deb13u4+jmsc1_arm64.deb` | `70d25b1a229cf74ed0c9c0a3623bf583a737e6673fd03ad53821e6de4aaacd38` |
| `jmsc200a-lxqt-wayland-session_0.1.1-1jmsc1_all.deb` | `b06f931d551a7fa4af409a8716c777bac3e08786949c2902f517a157eddec2d7` |
| `jmsc200a-pipewire-bt-aac_1.4.2-1jmsc2_arm64.deb` *(non-free dep)* | `9914dfb0001284b77e496ec98c77013cfc7b06bed04cb1ea8cc41f3cb6342f2e` |
| `jmsd200a-media-debs-arm64.zip` (`ffmpeg -5jmsc1` + `kodi 22`) | `3dc97b488daeb500e1fc047962ed3b581042057bc6cf0ade314e8b701429a0aa` |
| `jmsd200a-linux-0.1.0-jmsd1.zip` *(built earlier, 169.9 MiB)* | `6f4dc833bb468990f76ce845f161f8c828b37bd0c42abeed940af0cb5c830fd5` |

---

## 6. Hard Safety Rules & Licensing Boundaries

- **FORBIDDEN MMIO (hangs/bricks SoC if raw-read/written):** `0xfe300000`, `0x0100002a`, `0xfe331000..0xfe332fff`, `0xfe044000`.
- **FORBIDDEN hardware action:** Never short `emmc_1.8` (`VCCQ`).
- **FORBIDDEN partitions to touch:** `bootloader*`, `reserved`, `tee`, `factory`, `cri_data`, `param`, `frp`, `super`, `vbmeta*`, `dtbo_b`, `vendor_boot_b`, active `boot_b`, `/cache/rescue_b.img`, Android `userdata`.
- **Licensing:** `jmsd200a-linux` is strictly **GPL-2.0-only**. Do **not** copy code from PolyForm Strict `OpenJioSTB-Systemless`. Do **not** redistribute OEM firmware (`rtl8822cs_*`, `rtw8822c_*`, `video_ucode.bin`, OP-TEE `.ta`), `libfdk-aac`, or personal disk images.
- **Always** keep `JMSD200A` eMMC at `HS200` (never re-enable `mmc-hs400-1_8v;`).

---

## 7. Open Research Targets (For External Agent)

### A. HDMI-CEC (`aocec@fe044000`) — SOLVED & LIVE-VERIFIED
- **Patches:** `patches/kernel/0003-media-cec-meson-ao-cec-g12a-add-SC2-S905X4-CEC-B.patch` and `0004-arm64-dts-amlogic-jmsd200a-enable-HDMI-CEC.patch`.
- **Verified live against Redmi TV (`0.0.0.0`):**
  - SC2 CEC-B register offset is **`+0x38`** (`GEN_CNTL=0x40`, `RW=0x44`, `INTR_MASKN=0x48`, `INTR_CLR=0x4c`, `INTR_STAT=0x50`).
  - `CLKCTRL_CECB_CTRL0/1` (`0xd02db2dc` / `0x0000a007` in Android `dump_reg`) matched `s4_32k_div_table` verbatim; DT `assigned-clocks` sets `32768 Hz` without modifying `s4-peripherals.c` (which lacks `CLK_SET_RATE_PARENT` on `s4_cecb_32k_sel`).
  - `ao-cec-g12a-sc2` pulses reset, enables `SYS_CLK_EN | CLK_ENABLE` (`0x0000710a`), sets `CECB_CTRL2_RISE_DEL_MAX=8`, and initializes IRQ/adapter **after** clocks are active.
  - Result: `/dev/cec0`, IRQ `35` (`GICv2 212 Edge`), `Physical Address: 2.0.0.0`, `IMAGE_VIEW_ON`, `REPORT_POWER_STATUS` (`36 ms` RTT), Mi TV lists `'JMSD200A Linux'` on HDMI-2, `cec-compliance -d0`: `1/1 OK, 0 failed, 0 warnings`.
- **Remaining minor follow-up:** Enable `CONFIG_MEDIA_CEC_RC=y` in a full kernel rebuild for kernel `/dev/input` TV remote keys.

### B. Other Open Items
- **Mainline `torvalds/linux` rebase:** Track patch groups in `docs/MAINLINE_KERNEL_ROADMAP.md` (SC2 `tohdmitx`, `sc2-cpufreq` + DSU, `s4-pll` GP0, `a4` pinctrl, `aml-vdec-drv` + OP-TEE, `meson-drm`, USB3 PHY, `rtw88_8822cs`).
- **Generic `ophub/amlogic-s9xxx-armbian` comparison:** No preconfigured `jmsd200a` DTB exists in `ophub`; generic SC2 DTBs lack HDMI audio, `v4l2-request` VDEC, `HS200` `BJTD4R` quirk, and `JMSD200A` LED polarities. Only worth consulting for `meson-sc2` patch diffs (e.g. CEC) or userspace tooling.
- **Kodi 22 (`build/build-kodi.sh`):** 5–8 h under x86_64 QEMU (~40 min native on 8-core arm64 VM/CI).
- **Remaining live checks:** 1080p HEVC / VP9 / AV1 software-fallback live playback, Bluetooth headphone A2DP/AAC playback, Wi-Fi AP association, IR remote keymaps (`rc0` tables `0xfb04`/`0xfe01`/`0xbd02` in `rootfs/input/jmsd200a.toml`, `CONFIG_LIRC` unset).
- **BLE remote (`0509:0113` / `0509:0114`) — SOLVED & LIVE-VERIFIED:** Fixed by `rootfs/input/61-jmsd200a-ble-remote.hwdb` (`c0041` → `enter`) and Debian `firmware-realtek 20250410-2` `rtl8822cs_fw.bin` (`0xb5d66dcb`, keeping the unit's 84-byte `rtl8822cs_config.bin`). See [BLE_REMOTE_RESEARCH_HANDOFF.md](BLE_REMOTE_RESEARCH_HANDOFF.md) and [INPUT_REMOTE_PLAN.md](INPUT_REMOTE_PLAN.md).
- **Image builder note:** `scripts/02b_build_image_chroot.sh` wires all `rootfs/desktop/`, `rootfs/media/`, and `rootfs/input/` overlays (keeping LightDM as default display manager, `greetd` helpers dormant unless enabled, and `jmsd200a-webremote.service` opt-in).
