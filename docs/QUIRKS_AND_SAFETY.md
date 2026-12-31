# JMSD200A Quirks, Fixes & Safety Rules

Every trap encountered during bring-up and how it is permanently handled in this repo:

1. **eMMC `HS400` hangs `beta3` (`BJTD4R`):**
   - `mmc-hs400-1_8v;` hung during the `1 MiB` `dump_dmesg` write (`+56M` zeros).
   - Fixed in `dts/meson-sc2-s905x4-jio-jmsd200a.dts` & enforced by `01_build_artifacts.py` (`HS200` `200 MHz`, 8-bit, `1.80 V`).
2. **SC2 `tohdmitx` audio enable bits:**
   - Upstream commit `163f9cc10` (`amlogic,sc2-tohdmitx`): SC2 has no single enable at bit 31 — BCLK is **bit 28** and data is **bit 29**.
3. **Missing `#!/bin/sh` shebang causes `ENOEXEC`:**
   - Both `systemd` (`203/EXEC`) and `systemd-udevd` reject shebang-less shell scripts. Fixed on `rootfs/jmsd200a-audio.sh` and paired with `jmsd200a-audio.service` (`Before=display-manager.service`) so PipeWire sees `output:hdmi-stereo` on login.
4. **USB 3.0 HDDs — `uas.ko` & Seagate `0bc2:2312` BOT quirk:**
   - `uas.ko` is a zero-dependency module (not built-in) in `7.3.9-jmsc200a-b3`. `01_build_artifacts.py` includes it alongside the 4 USB PHY/controller modules so UASP enclosures work at `5000M`.
   - **Cold-spin-up UAS hang (`0bc2:2312` Seagate Expansion):** On cold boot, `0bc2:2312` can hang silently right after `scsi 0:0:0:0: Direct-Access Seagate Expansion` with `sda` never attaching (`initrd-usb` hits `usb-fallback` at `31.88s`). Android avoids this by using `usb-storage` (BOT), recovering cleanly after disconnect/reset in `5.2s`.
   - **Fix (no kernel rebuild needed):** Pass `--extra-args "usb-storage.quirks=0bc2:2312:u"` to `scripts/04_boot_usb_oneshot.py` to force `usb-storage` (BOT) at `5000M`.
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
    - `usb usb2-port1: config error` (during HDD spin-up/reset), `panfrost ... error -ENODEV: _opp_set_regulators: no regulator (mali) found`, and `hdmi-audio-codec ... ASoC error (-22)` can appear harmlessly during boot.
    - Upstream `main-rootfs.tar.gz` leaves `JMSC200A`-targeted `90-jmsc200a-led.rules`, `91-jmsc200a-audio.rules`, `jmsc200a-vendorfw.service`, and `jmsc200a-button.service` — harmless no-ops alongside `jmsd200a-*` overrides.
14. **LXQt Wayland (`labwc`) first-run loop & revert:**
    - Switching LightDM `user-session=lxqt-wayland` in `/etc/lightdm/lightdm.conf.d/50-jmsd.conf` launches `labwc` (`Type=wayland`, `Xwayland :0`).
    - **First-run loop:** If `~/.config/lxqt/session.conf` lacks `compositor=labwc`, `startlxqtwayland` launches `labwc -C /usr/share/lxqt/wayland/firstrun -S lxqt-config-session` — closing that window exits the session and autologin loops right back into it.
    - **Fix:** Add `compositor=labwc` under `[General]` in `~/.config/lxqt/session.conf`, then `sudo systemctl restart lightdm` (creates `~/.config/labwc/` and launches `lxqt-session`, `lxqt-panel`, `pcmanfm-qt`, and `swaybg`).
    - **Mi TV resolution & blanking:** `labwc` picks the EDID preferred mode (`1360x768`) and enables `swayidle` (5-min `wlopm --off`, dropping HDMI TMDS/ELD). Install `wlr-randr`, comment out `swayidle` in `~/.config/labwc/autostart`, and add `wlr-randr --output HDMI-A-1 --mode 1920x1080@60 >/dev/null 2>&1 &`.
    - Revert to Xorg at any time: set `user-session=lxqt` and run `sudo systemctl restart lightdm`.
15. **`vainfo` over non-interactive SSH:**
    - `/etc/environment.d/50-jmsc200a-vaapi.conf` sets `LIBVA_DRIVER_NAME=v4l2_request` for desktop/user sessions. Over plain SSH, pass `LIBVA_DRIVER_NAME=v4l2_request vainfo --display drm --device /dev/dri/renderD128`.
16. **LXQt Wayland (`labwc`) taskbar disappearing / UI glitching:**
    - Root causes on custom server-based images:
      - Using Debian stock `Mesa 26.1.6-1~bpo13+1` + stock `labwc 0.8.3-1` instead of upstream Desktop's patched **`Mesa 26.1.6-1~bpo13+1jmsc1`** (Panfrost exit fix) + **`labwc 0.8.3-1jmsc2`** (focus fixes).
      - Incomplete Wayland package set (`--no-install-recommends lxqt-core` missing `qt6-wayland`, `xdg-desktop-portal-lxqt`, `xdg-desktop-portal-wlr`, `lxqt-qtplugin`, `lxqt-policykit`, `lxqt-notificationd`, `kanshi`, `wlopm`).
      - Having `window_manager=openbox` in `session.conf`, keeping `desktopswitch`/`showdesktop`/`tray` in `panel.conf`, or launching bare `swaybg` + racing `wlr-randr` in `labwc/autostart` instead of `jmsc200a-lxqt-desktop`.
      - Installing `jmsc200a-labwc.pref` when stock Debian `labwc 0.8.3-1` is installed pins it to priority `50`.
    - **Permanent fix:** build from upstream's `beta3.1` Desktop ZIP (`./install.sh --build-artifacts`, then `./install.sh --build-image`), which automatically selects `prebuilt` mode in `scripts/02b_build_image_chroot.sh` (or use the updated full package set + cleaned `panel.conf`/`rc.xml` in `full` mode).
17. **Mi TV EDID flips preferred mode to `1360x768` on re-login:**
    - `XMD Mi Tv` occasionally promotes `1360x768` over `1920x1080` after logout/re-login.
    - **Fix:** install `rootfs/desktop/kanshi-1080p.conf` as `~/.config/kanshi/config` (or pass `--kanshi-1080p` to `install.sh --build-image`). `labwc-autostart` starts `kanshi` automatically without racing `lxqt-panel`.
18. **`nm-tray` "Edit connection" fails (`xterm: FailedToStart`):**
    - `nm-tray 0.5.1` hardcodes `xterm -e nmtui-edit`. `02b_build_image_chroot.sh` now installs `nm-connection-editor`, `wvkbd`, and a tiny `/usr/local/bin/xterm` → `qterminal` shim.
19. **First-boot `jmsc200a-vendorfw.service` targets LP slot 0 only:**
    - Upstream's unit calls `/usr/local/sbin/jmsc200a-vendorfw` (fails on `JMSD200A`'s `vendor_b` in LP slot 1). `rootfs/50-jmsd200a-vendorfw.conf` overrides `ExecStart=` to call `/usr/local/sbin/jmsd200a-vendorfw --super /dev/super` automatically before `tee-supplicant` and `jmsc200a-vdec`.
20. **`RTL8822CS` BT (`hci_uart_h5` / `serial0-0`) `-110` TX timeouts after idle:**
    - `serial0-0` defaults to `power/control=auto` (`autosuspend_delay_ms=6000`), causing `-110` timeouts on `0x0c52`/`0x0c24`/`0x2005`/`0x2041` and stuck `InProgress` scans.
    - **Fix:** `rootfs/86-jmsd200a-bt-no-suspend.rules` sets `ATTR{power/control}="on"` for `hci_uart_h5`.
