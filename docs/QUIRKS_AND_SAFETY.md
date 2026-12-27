# JMSD200A Quirks, Fixes & Safety Rules

Every trap encountered during bring-up and how it is permanently handled in this repo:

1. **eMMC `HS400` hangs `beta3` (`BJTD4R`):**
   - `mmc-hs400-1_8v;` hung during the `1 MiB` `dump_dmesg` write (`+56M` zeros).
   - Fixed in `dts/meson-sc2-s905x4-jio-jmsd200a.dts` & enforced by `01_build_artifacts.py` (`HS200` `200 MHz`, 8-bit, `1.80 V`).
2. **SC2 `tohdmitx` audio enable bits:**
   - Upstream commit `163f9cc10` (`amlogic,sc2-tohdmitx`): SC2 has no single enable at bit 31 — BCLK is **bit 28** and data is **bit 29**.
3. **Missing `#!/bin/sh` shebang causes `ENOEXEC`:**
   - Both `systemd` (`203/EXEC`) and `systemd-udevd` reject shebang-less shell scripts. Fixed on `rootfs/jmsd200a-audio.sh` and paired with `jmsd200a-audio.service` (`Before=display-manager.service`) so PipeWire sees `output:hdmi-stereo` on login.
4. **UASP SATA-to-USB3 HDDs require `uas.ko` in initramfs:**
   - `uas.ko` is a zero-dependency module (not built-in) in `7.3.9-jmsc200a-b3`. `01_build_artifacts.py` includes it alongside the 4 USB PHY/controller modules so UASP enclosures (`0bc2:2312` Seagate Expansion) boot cleanly at `5000M`.
   - Bus-powered 2.5" HDDs draw ~0.5–0.9A peak on spin-up; use a powered USB 3.0 hub if a drive clicks or disconnects under load.
5. **Android `super` LP metadata slot 1 (`vendor_b`):**
   - Active `vendor_b` resides in LP metadata slot **1** on `JMSD200A` (slot 0 only lists `vendor_a`). `rootfs/jmsd200a-vendorfw.py` scans slots `1, 0, 2` read-only.
6. **Real-RPMB `tee-supplicant` required:**
   - Debian's `tee-supplicant` package builds with `RPMB_EMU=ON`, which breaks Amlogic OP-TEE 3.8 secure storage. Always use upstream `beta3`'s `RPMB_EMU=OFF` binary (verified `!ioctl_emu`, real `/dev/mmcblk%urpmb`).
7. **10-minute X11 DPMS blanking drops HDMI link/ELD:**
   - On Mi TV sinks, `dpms=Off` causes `"video not supported"` and `HDMI: Unknown ELD version 0`. `rootfs/10-meson.conf` disables `BlankTime`/`StandbyTime`/`SuspendTime`/`OffTime` and `HDMI-1` `DPMS`.
8. **Mesa `25.0.7` hangs Mali-G31; `26.1.6` needs `opengl-glfinish=yes`:**
   - Pin `src:mesa` from `trixie-backports` (`26.1.6-1~bpo13+1`) and keep `opengl-glfinish=yes` in `mpv.conf` until Mesa `26.3` / `beta4`.
9. **`cpufreq` `schedutil` rate limit:**
   - SC2 PLL transitions go through TF-A (`0.3–1.5 ms`). `rootfs/jmsc200a-cpufreq.conf` raises `rate_limit_us` from `1500` to `20000` (20 ms).
10. **Wi-Fi mixed WPA2/WPA3 APs:**
    - Force WPA2 on mixed APs (`nmcli con modify "<SSID>" wifi-sec.key-mgmt wpa-psk`) to avoid `AssocResp status=30` timeouts; keep `rtw88.conf` (`disable_lps_deep=y`).
11. **Do NOT shrink/repartition Android `userdata`:**
    - `mmcblk0` has **no GPT/MBR** (uses Amlogic's proprietary `mpt` table inside `reserved` @ 64 MiB), **zero unallocated trailing space**, and `userdata` (`dm-12`) uses `fileencryption=aes-256-xts` + metadata encryption (`checkpoint=block`).
12. **Do NOT touch dangerous MMIO or hardware pins:**
    - Never raw-read/write `0xfe300000`, `0x0100002a`, `0xfe331000..0xfe332fff`, or `0xfe044000`.
    - Never short `emmc_1.8` (`VCCQ` power rail).
    - Never flash active `boot_b`, wipe `/cache/rescue_b.img`, or run upstream's eMMC `install.sh` on a dual-boot box.
13. **Minor benign log lines:**
    - `aml-vdec-drv: error, Invalid modification_of_pic_nums_idc command` and `h264 decoder is already destroyed or not created!` appear harmlessly during H.264 playback/teardown on `beta3`.
    - Upstream `main-rootfs.tar.gz` leaves `JMSC200A`-targeted `90-jmsc200a-led.rules`, `91-jmsc200a-audio.rules`, `jmsc200a-vendorfw.service`, and `jmsc200a-button.service` — harmless no-ops alongside `jmsd200a-*` overrides.
