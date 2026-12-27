# Live-Verified Hardware Matrix (`JMSD200A` / `7.3.9-jmsc200a-b3`)

Verified on `JMSD200A` (`ohm` / `sc2_s905x4_ah212`, Amlogic S905X4, `1.9 GiB` RAM, `BJTD4R` `29.1 GiB` eMMC, rooted Magisk active `_b`, `/cache/rescue_b.img` untouched, Option B USB 3.0 dual-boot).

| Subsystem | Status | Verified Details |
| --- | --- | --- |
| **SoC / CPU / KVM** | Working | `4× Cortex-A55`, EL2, `/dev/kvm`, `cpufreq-dt` (`amlogic-sc2-cpufreq: speed bin 0`), 13 steps `100–2004 MHz`, `schedutil/rate_limit_us=20000` |
| **RAM / zram** | Working | `1.9 GiB` RAM + `~950 MiB` zstd zram swap |
| **Thermals** | Working | `~39–42°C` idle |
| **Storage (USB 3.0 HDD)** | Working | Seagate Expansion (`0bc2:2312`) on `Bus 002.Port 001` via **`uas` (`uas.ko`) at `5000M` SuperSpeed** (`109G` ext4 `jmsd-root`, `Archive` `355.8G` untouched) |
| **Storage (USB 2.0)** | Working | Native host (`dr_mode="host"`), keyboard/mouse (`usbhid`) working |
| **eMMC (`mmcblk0`)** | Working | **`HS200`** (`199999997 Hz`, 8-bit, `1.80 V`). **Never enable `mmc-hs400-1_8v;`** (`BJTD4R` hangs during `dump_dmesg` write). All Android partitions `RO=1` |
| **Display / GPU** | Working | Seamless boot-logo adoption `1920x1080@60`, **Mali-G31 Panfrost 1.7.0**, **`Mesa 26.1.6-1~bpo13+1`**, Xorg `10-meson.conf` (`PrimaryGPU` + `DPMS` off) |
| **HDMI Audio + PipeWire** | Working | `amlogic,sc2-tohdmitx` (bits 28 & 29), `card 0: JMSD200A`, `jmsd200a-audio.service` (`Before=display-manager.service`), `axg-sound-card.conf`, `Mi Tv` ELD (LPCM/AC-3/E-AC-3/DTS/DTS-HD/TrueHD), PipeWire `output:hdmi-stereo` (`vol: 0.80`) — **3-note chime & 6ch AAC movie audio confirmed audible** |
| **Hardware VDEC** | Working | `/dev/video1` (`aml-vdec-drv`, `/dev/media0`, `platform:fe320000.video-codec`), `optee: rev 3.8`, `RPMB_EMU=OFF` `tee-supplicant`, FW copied RO from `vendor_b` (**LP slot 1**). `vainfo` (`v4l2_request`): `MPEG2`, `H264`, `HEVC`/`HEVC10`, `VP9`/`VP9-2`, `AV1`. **Live-verified:** `1080p24` Sintel decoded headless at **~143 fps** (`1.68s`); `1080p30` ~24 Mbps BBB crisp via `mpv --hwdec=vaapi`; **`1080p24` + `AAC 6ch 48 kHz` BBB played crisp with audio via true zero-copy `EGL dmabuf interop`** (`GL_EXT_EGL_image_storage`, zero Mesa 26.1 GPU faults with `opengl-glfinish=yes`) |
| **Ethernet (`end0`)** | Working | `100Mbps/Full`, DHCP default (`jmsc200a.local` mDNS), opt-in `--static-ip` |
| **Wi-Fi (`wlan0`)** | Working | `RTL8822CS` (`rtw88_8822cs`, `disable_lps_deep=y`, 5 GHz; use `wpa-psk` on mixed WPA2/WPA3 APs) |
| **Bluetooth (`hci0`)** | Working | `RTL8822CS` (BT 5.1, `fw 0x9de58770`, BLE `1M/2M/Coded`), live scan verified, PipeWire BlueZ5 codecs (`aptx`, `faststream`, `g722`, `lc3`, `ldac`, `opus`, `sbc`) + adaptive LDAC (`auto`) |
| **LEDs & IR** | Working | `jmsd:green:power` (solid green running), `jmsd:red:power` (`rc-feedback`, solid red on clean shutdown via `jmsd200a-led`), `rc0` (`meson-ir`; `/dev/lirc0` absent as `beta3` unsets `CONFIG_LIRC`) |
| **Systemd** | Clean | `0` failed units |
| **HDMI CEC** | Deferred | `aocec@fe044000` deferred to upstream `beta4` (direct writes hang SoC) |
| **Encrypted Android `userdata`** | Untouched | `dm-default-key` + `fileencryption=aes-256-xts` + `checkpoint=block` on Amlogic `reserved` `mpt` table (no GPT; zero trailing space) |
