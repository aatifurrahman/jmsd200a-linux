# Live-Verified Hardware Matrix (`JMSD200A` / `7.3.9-jmsc200a-b3`)

Verified on `JMSD200A` (`ohm` / `sc2_s905x4_ah212`, Amlogic S905X4, `1.9 GiB` RAM, `BJTD4R` `29.1 GiB` eMMC, rooted Magisk active `_b`, `/cache/rescue_b.img` untouched, Option B USB 3.0 dual-boot).

| Subsystem | Status | Verified Details |
| --- | --- | --- |
| **SoC / CPU / KVM** | Working | `4× Cortex-A55`, EL2, `/dev/kvm`, `cpufreq-dt` (`amlogic-sc2-cpufreq: speed bin 0`), 13 steps `100–2004 MHz`, `schedutil/rate_limit_us=20000` |
| **RAM / zram** | Working | `1.9 GiB` RAM + `~950 MiB` zstd zram swap |
| **Thermals** | Working | `~39–42°C` idle |
| **Storage (USB 3.0 HDD)** | Working | Seagate Expansion (`0bc2:2312`) on `Bus 002.Port 001` at **`5000M` SuperSpeed** (`110G` ext4 `jmsd-root`, `Archive` `355.8G` auto-mounted at `/mnt/archive` with `nofail`). Use `usb-storage.quirks=0bc2:2312:u` (`usb-storage` BOT) to avoid cold-spin-up UAS hang |
| **Storage (USB 2.0)** | Working | Native host (`dr_mode="host"`), keyboard/mouse (`usbhid`) working |
| **eMMC (`mmcblk0`)** | Working | **`HS200`** (`199999997 Hz`, 8-bit, `1.80 V`). **Never enable `mmc-hs400-1_8v;`** (`BJTD4R` hangs during `dump_dmesg` write). All Android partitions `RO=1` |
| **Display / GPU** | Working | Seamless boot-logo adoption `1920x1080@60`, **Mali-G31 Panfrost 1.7.0**, **`Mesa 26.1.6-1~bpo13+1`**. Verified on **both** Xorg (`10-meson.conf`, `PrimaryGPU`, `DPMS` off) and **LXQt Wayland (`lxqt-wayland-session 0.1.1` + `labwc 0.8.3` + `Xwayland`)** with zero Panfrost GPU faults |
| **HDMI Audio + PipeWire** | Working | `amlogic,sc2-tohdmitx` (bits 28 & 29), `card 0: JMSD200A`, `jmsd200a-audio.service` (`Before=display-manager.service`), `axg-sound-card.conf`, `Mi Tv` ELD (LPCM/AC-3/E-AC-3/DTS/DTS-HD/TrueHD), PipeWire `output:hdmi-stereo` — **3-note chime & 6ch AAC movie audio confirmed audible** |
| **Hardware VDEC** | Working | `/dev/video1` (`aml-vdec-drv`, `/dev/media0`, `platform:fe320000.video-codec`), `optee: rev 3.8`, `RPMB_EMU=OFF` `tee-supplicant`, FW copied RO from `vendor_b` (**LP slot 1**). `vainfo` (`v4l2_request`): `MPEG2`, `H264`, `HEVC`/`HEVC10`, `VP9`/`VP9-2`, `AV1`. **Live-verified (1080p24 BBB, 720 frames / 30 s):** private **FFmpeg `armsoc-9.0.2` (`-hwaccel v4l2request`)** in **`4.99s` (`144 fps`, `6.0x` realtime)**; **GStreamer `v4l2slh264dec`** (patched `jmsc200a-gst-v4l2codecs-fix`) in **`5.32s` (`135 fps`, `5.6x` realtime)**; **`mpv --hwdec=vaapi`** (`AO: [pipewire] 48000Hz 5.1 6ch floatp`, `VO: [gpu] 1920x1080 vaapi[nv12]`) crisp on **both X11 and Wayland (`labwc`)**, zero Panfrost GPU faults |
| **Ethernet (`end0`)** | Working | `100Mbps/Full`, DHCP default (`jmsd200a.local` mDNS), opt-in `--static-ip` |
| **Wi-Fi (`wlan0`)** | Working | `RTL8822CS` (`rtw88_8822cs`, fw `9.9.15` / WOW `9.9.4`, `disable_lps_deep=y`); live scan verified **2.4 GHz (`260 Mbit/s`) & 5 GHz (`540 Mbit/s`) at 100% signal** (use `wpa-psk` on mixed WPA2/WPA3 APs) |
| **Bluetooth (`hci0`)** | Working | `RTL8822CS` (BT 5.1, `fw 0x9de58770`, BLE `1M/2M/Coded`), `UP RUNNING` (`errors:0`), live scan verified, PipeWire BlueZ5 codecs (`aptx`, `faststream`, `g722`, `lc3`, `ldac`, `opus`, `sbc`) + adaptive LDAC (`auto`) + optional `jmsc200a-pipewire-bt-aac` (`libfdk-aac2t64` `2.0.3-1`, `libspa-codec-bluez5-aac.so`) |
| **LEDs & IR** | Working | `jmsd:green:power` (solid green running), `jmsd:red:power` (`rc-feedback`, solid red on clean shutdown via `jmsd200a-led`), `rc0` (`meson-ir`; `/dev/lirc0` absent as `beta3` unsets `CONFIG_LIRC`) |
| **Systemd** | Clean | `0` failed units |
| **HDMI CEC** | Working | `/dev/cec0` (`fe044000.cec`, `ao-cec-g12a-sc2`, offset `+0x38`, `GPIOH_3` func 5 `cec_b`, SPI `180` / IRQ `35`, `pclk=166.67 MHz`, `core=32768 Hz` via `assigned-clocks`, `rise_del=8`). Verified vs Redmi TV (`0.0.0.0`): physical address `2.0.0.0`, `IMAGE_VIEW_ON`, `REPORT_POWER_STATUS` (`36 ms` RTT), TV lists `'JMSD200A Linux'` on HDMI-2, `cec-compliance -d0`: `1/1 OK, 0 failed, 0 warnings`. *(RC `/dev/input` keymaps need `CONFIG_MEDIA_CEC_RC=y` in a full kernel rebuild.)* |
| **Encrypted Android `userdata`** | Untouched | `dm-default-key` + `fileencryption=aes-256-xts` + `checkpoint=block` on Amlogic `reserved` `mpt` table (no GPT; zero trailing space) |
