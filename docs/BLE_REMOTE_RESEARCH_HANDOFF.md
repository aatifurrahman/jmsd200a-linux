# Research Handoff: Generic JioSTB BLE Remote (`0509:0113` / `0509:0114`) on Mainline Linux

> **Purpose:** Self-contained, anonymized technical handoff for an external research agent investigating reliable BLE HID-over-GATT (HOGP) remote control integration on mainline Linux (`6.x`/`7.x`, BlueZ `5.8x`, `hid-generic`/`uhid`, `labwc`/wlroots Wayland, LXQt, and Kodi).
>
> **Important disambiguation:** Older community notes and Android `/vendor/etc/remote.txt` reference `1d5a:c081` / `1d5a:c082` (generic G20-family IDs). **Do not assume `1d5a` applies here.** The actual paired hardware remote on this unit reports **`VID 0x0509`, `PID 0x0113`** (`Modalias: bluetooth:v0509p0113d0000`), with an identical sibling keylayout for **`0509:0114`**.

---

## 1. Platform & Observed Hardware Baseline

| Component | Verified Value |
| --- | --- |
| SoC / Board | Amlogic SC2 (`S905X4`, `arm64`), Android TV STB running mainline Linux |
| Kernel | Linux `7.3.9` (`aarch64`, Debian 13 `trixie` userspace) |
| Bluetooth Controller | Realtek `RTL8822CS` (SDIO Wi-Fi `024c:c822`, **UART H5 `hci_uart` BT** — `btusb` is irrelevant) |
| Kernel HID/Input Config | `CONFIG_UHID=m`, `CONFIG_BT_HIDP=m`, `CONFIG_HID_GENERIC=y`, `CONFIG_INPUT_UINPUT=m` |
| Desktop / Players | `labwc 0.8.3` (wlroots Wayland) + LXQt; Kodi `22` (GBM/DRM); Firefox / mpv |
| Remote Identity | BLE HOGP (`HID_HOST`), **`Modalias: bluetooth:v0509p0113d0000`** (sibling keylayout: `0509:0114`, byte-identical) |
| Stock Android Companion | `com.jio.remote.btserver` (`HidHostService`), `com.stb.smartremote` |
| Observed Linux Symptom | After pairing & connecting on Linux, pressing navigation buttons produced no useful control and the desktop UI glitched/lagged |

---

## 2. Verified Key Map (From Android `/system/usr/keylayout/Vendor_0509_Product_0113.kl`)

`Vendor_0509_Product_0113.kl` and `Vendor_0509_Product_0114.kl` are byte-identical. Because Android maps Linux `evdev` keycodes (`linux/input-event-codes.h`), the left column reflects the exact codes expected from the kernel/HID descriptor (to be re-confirmed live with `evtest` on Linux):

| Linux Code | Linux Name (Standard `input-event-codes.h`) | Android Key | Likely Physical Button |
| --- | --- | --- | --- |
| `103` | `KEY_UP` | `DPAD_UP` | Up |
| `108` | `KEY_DOWN` | `DPAD_DOWN` | Down |
| `105` | `KEY_LEFT` | `DPAD_LEFT` | Left |
| `106` | `KEY_RIGHT` | `DPAD_RIGHT` | Right |
| `353` | **`KEY_SELECT`** | `DPAD_CENTER` | OK / Center (**not** `KEY_ENTER` `28`) |
| `158` | **`KEY_BACK`** | `BACK` | Back (**not** `KEY_ESC` `1`) |
| `172` | **`KEY_HOMEPAGE`** | `HOME` | Home (**not** `KEY_LEFTMETA` / `Super`) |
| `116` | `KEY_POWER` | `POWER` | Power |
| `115` / `114` / `113` | `KEY_VOLUMEUP` / `KEY_VOLUMEDOWN` / `KEY_MUTE` | Vol / Mute | Volume & Mute |
| `402` / `403` | `KEY_CHANNELUP` / `KEY_CHANNELDOWN` | `CHANNEL_UP` / `DOWN` | Ch+ / Ch- |
| `217` | `KEY_SEARCH` | `ASSIST` | Mic / Assistant button |
| `164` / `168` / `208` / `167` | `KEY_PLAYPAUSE` / `KEY_REWIND` / `KEY_FASTFORWARD` / `KEY_RECORD` | Media | Transport keys |
| `138` / `377` | `KEY_HELP` / `KEY_TV` | `HELP` / `TV` | Help / TV |
| `2`–`11` | `KEY_1`–`KEY_0` | `1`–`0` | Numeric keypad |
| `63`, `66`, `67`, `68`, `87`, `88` | `KEY_F5`, `KEY_F8`, `KEY_F9`, `KEY_F10`, `KEY_F11`, `KEY_F12` | `F5`, `INFO`, `PROG_BLUE`, `YELLOW`, `GREEN`, `RED` | Color / Info / Function |
| `183`–`187` | `KEY_F13`–`KEY_F17` | `F6`, `F8`, `F7`, `F4`, `F10` | Dedicated app/hotkeys |

**Note:** Wayland/wlroots desktops (`labwc`, LXQt, Chromium, Firefox) frequently ignore `KEY_SELECT` (`353`), `KEY_BACK` (`158`), and `KEY_HOMEPAGE` (`172`), expecting `KEY_ENTER`, `KEY_ESC`, and `Super`/menu bindings instead.

---

## 3. Specific Research Questions (Answer With Primary Sources)

Please research **only** verified mainline Linux, BlueZ, `systemd`/`hwdb`, Realtek `hci_uart`, and Wayland/wlroots facts (cite commit hashes, mailing list threads, or upstream docs; clearly label anything unverified):

1. **Identity & Mainline HID Support for `0509:0113` / `0509:0114`:**
   - Who is Bluetooth SIG / USB-IF vendor `0x0509` (note: verify whether `0x0509` is a Bluetooth SIG Company ID vs USB VID — e.g., Realtek/Beken/Telink/Amlogic/Jio OEM)?
   - Are there any known `hid-ids.h`, `hid-quirks.c`, `systemd` `60-keyboard.hwdb`, or Linux/BlueZ issue reports for `0509:0113` or `0509:0114` (or closely related Android TV BLE remotes)?
   - Does `hid-generic` work cleanly, or does it ship a malformed HID report descriptor / duplicate consumer+keyboard interfaces / missing key-release events?

2. **Root Cause of "No Useful Control + Glitched UI" on `labwc`/LXQt:**
   - Could `KEY_SELECT`/`KEY_BACK`/`KEY_HOMEPAGE` + high-rate stuck/repeated events cause UI glitches in `labwc 0.8.3` / LXQt / `seatd`?
   - What is the cleanest **minimal, userspace-only** remapping layer for Wayland + Kodi:
     - `udev` `hwdb` (`/etc/udev/hwdb.d/61-*.hwdb`, mapping `MSC_SCAN` → `enter`/`esc`/`leftmeta` — note: check whether `hwdb` breaks Kodi's `KEY_SELECT`/`KEY_BACK` handling!)
     - vs `labwc` `rc.xml` keybinds + `repeatRate`/`repeatDelay`
     - vs `keyd` / `evsieve` / `input-remapper` (prefer lightest C/Rust GPL tool suited for `1.9 GiB` RAM, zero Python daemons if avoidable).

3. **BlueZ `5.8x` + `RTL8822CS` (UART H5) BLE Stability & Reconnect:**
   - Are there known **Realtek `RTL8822CS` `btrtl`/`hci_h5`** bugs on Linux `6.x`/`7.x` with BLE HOGP connection parameters, PHY updates, MTU negotiation, or lost key-release notifications (leading to phantom key repeats)?
   - Recommended **`/etc/bluetooth/input.conf`** and **`/etc/bluetooth/main.conf`** `[LE]` / `[GATT]` settings (specifically evaluate `UserspaceHID=persist`, `Privacy`, `MinConnectionInterval`/`MaxConnectionInterval`/`ConnectionLatency`, `FastConnectable`, `ReconnectAttempts` — **explain trade-offs and avoid unsafe `ClassicBondedOnly=false`**).
   - Dual-boot pairing friction: how to cleanly share or document **Bluetooth LTK/IRK/CSRK dual-boot pairing** (or avoid re-pairing every time the box switches between Android and Linux — note: **do not** include real keys in any example).

4. **Dedicated Voice / Mic Button (`KEY_SEARCH` `217`) & Proprietary Reports:**
   - Does `0509:0113` expose standard BLE HID audio reports, vendor-specific `hidraw` reports (e.g., ADPCM/SBC/Opus), or Android `ATV Voice` GATT service (`AB5E0001-...`)?
   - Is there any existing open-source Linux daemon for decoding Android TV BLE voice remotes, or should the mic key simply be remapped (e.g., toggle `wvkbd` OSK or launch search/menu)?

5. **Minimal Live Capture Checklist (For When Next Booted Into Linux):**
   - Provide the exact, minimal diagnostic commands (`btmon`, `bluetoothctl info`, `evtest`, `udevadm info`, `/sys/kernel/debug/hid/*/rdesc`, `dmesg`) and specify **exactly which anonymized fields** to paste back so keymaps/quirks can be finalized without guessing.

---

## 4. Constraints & Non-Goals

- **No kernel fork / custom `HID_QUIRK_*` unless proven necessary** by an actual HID report descriptor capture.
- **Keep recommendations lightweight & FOSS/GPL** (target: `1.9 GiB` RAM STB, no KDE Connect/KF6 bloat).
- **Do not rely on `CONFIG_LIRC` or `/dev/lirc0`** (not compiled in this kernel).
- **Do not fabricate `MSC_SCAN` values, GATT UUIDs, or untested BlueZ flags.** Clearly separate verified upstream facts from hypotheses awaiting live capture.
- **Never ask for or output real MAC addresses, Bluetooth LTKs, serial numbers, or personal identifiers.**

---

## 5. External Research Findings (Integrated — Awaiting Live Capture)

- **Identity (`0x0509`):** Bluetooth SIG Company ID `0x0509` belongs to *Garage Smart, Inc.* (likely borrowed/misused by the remote OEM). No `0x0509` entry exists in mainline `hid-ids.h`, `hid-quirks.c`, or systemd `60-keyboard.hwdb`. Start with `hid-generic`.
- **Why OK does nothing (`KEY_SELECT`, `353`):** In `xkb-data 2.41`, `<I361>` (`KEY_SELECT`) has **no keysym**, and Kodi `EvdevKeyMapping.cpp` has no fallback for it. **Remapping only `KEY_SELECT` → `enter` in `hwdb`** fixes both Wayland/LXQt and Kodi.
- **Keep `KEY_BACK` & `KEY_HOMEPAGE`:** `KEY_BACK` maps to `XF86Back` and `KEY_HOMEPAGE` to `XF86HomePage` (both mapped by Kodi; bind in `labwc` `rc.xml` if needed).
- **Remap tool choice:**
  - **Recommended:** `udev hwdb` (`rootfs/input/61-jmsd200a-ble-remote.hwdb`, zero daemon).
  - **Avoid `keyd`:** drops selected codes > 255 (no `KEY_SELECT` mapping).
  - **Fallback for chords/long-press:** `evsieve`.
- **BlueZ `input.conf` / `main.conf`:** Keep **`UserspaceHID=true`** and **`ClassicBondedOnly=true`**. **Avoid `UserspaceHID=persist`** (keeps keyboard node alive across disconnects, risking stuck keys). Leave `[LE]` connection intervals, latency, and `Privacy` at defaults until `btmon` proves an issue.
- **Voice key (`KEY_SEARCH`, `217`):** On next Linux boot, check `bluetoothctl info` for Android ATV Voice UUID `AB5E0001-...` (if present, [`ATVVoice`](https://github.com/b0o/ATVVoice) exposes it as a PipeWire mic; otherwise remap the button as a normal key).
- **Dual-boot pairing:** Verify both OSes share the same BT adapter address before transferring `LTK`/`EDIV`/`Rand`/`IRK`/`CSRK` to `/var/lib/bluetooth/<adapter>/<device>/info`.

### Live Linux Capture Commands (Do Not Paste Raw `.btsnoop`)
```bash
uname -r; bluetoothd -v; dpkg -l xkb-data kodi | tail -2
grep -n '<I361>' /usr/share/X11/xkb/symbols/inet
dmesg | grep -iE 'rtl_bt|fw version|hid|0509'
bluetoothctl info <MAC> | sed -E 's/([0-9A-F]{2}:){5}[0-9A-F]{2}/XX/g'
sudo cat /sys/kernel/debug/hid/0005:0509:011[34].*/rdesc
udevadm info /dev/input/eventX | grep -E 'ID_INPUT|ID_BUS|KEYBOARD_KEY'
sudo evtest /dev/input/eventX        # press each key once, then hold one
sudo btmon -w /tmp/hog.btsnoop       # during reconnect and any glitch (inspect locally)
```

---

## 6. Live Verification & Final Fix (Resolved)

Tested on mainline Linux `7.3.9-jmsc200a-b3` (`aarch64`, Debian 13 `trixie`, `bluez 5.82-1.1`, `xkb-data 2.42-1`, Kodi 22 GBM) with two physical `0509:0113` Jio BLE remotes:

- **Verified remote GATT profile:**
  - `Modalias: bluetooth:v0509p0113d0000` (standard 179-byte HID report descriptor: Keyboard ID `1`, Consumer Control ID `2`, Mouse ID `3`).
  - Android **ATV Voice** service UUID **`ab5e0001-5a21-4f05-bc7d-af01f617b664`** is present (optional `ATVVoice` candidate for mic support).
  - Additional vendor services: `00001920-...`, `00006287-...`, `0000d0ff-...` (Realtek BLE OTA/vendor).
  - Advertised manufacturer data carries Realtek (`0x005d`) `KMSWand` payload.
- **Confirmed `evdev` / `hwdb` fix:**
  - Installed `rootfs/input/61-jmsd200a-ble-remote.hwdb` mapping `KEYBOARD_KEY_c0041=enter` (`KEY_SELECT` `353` -> `KEY_ENTER` `28`). Verified active via `udevadm info` and `evtest` (clean `value=1` / `value=0` press/release on all captured keys).
- **Root cause of drops, stuck repeating keys, and Kodi flickering:**
  - The same remote stayed rock-solid on an x86_64 Ubuntu laptop (`Intel AX211`, BlueZ `5.85`), isolating the fault to the STB's `RTL8822CS` H5 stack.
  - On the STB running the older OEM Android `rtl8822cs_fw.bin` (`75,004 B`, `Realtech`, `fw_ver=0x9de58770`, `patches=3`), `btmon` and `journalctl` showed:
    - Repeated `hog-lib.c` ATT `0x0E` errors and missing `org.bluez.Battery1.Percentage` (`Trying to update an unregistered battery`).
    - Remote re-asserts `Connection interval: 10 ms`, **`Peripheral latency: 49`** (~500 ms sleep window), `Timeout: 3000 ms` via `L2CAP Connection Parameter Update Request` even after editing `[ConnectionParameters]` in BlueZ `info`.
    - Repeated **`433–437 ms`** latency spikes (exceeding evdev `REP_DELAY=250 ms`, `REP_PERIOD=33 ms`), followed by dropped connections (`Opcode 0x0406 failed: -107`) that left the last pressed key stuck repeating in Kodi until manual disconnect.
- **Permanent fix (verified across cold reboot):**
  - Replaced **only** `/lib/firmware/rtl_bt/rtl8822cs_fw.bin` with the version from Debian `trixie/non-free-firmware` `firmware-realtek 20250410-2` (`63,936 B`, **`fw version 0xb5d66dcb`**), **preserving** the unit-specific 84-byte `/lib/firmware/rtl_bt/rtl8822cs_config.bin`.
  - **Do not** run `apt install firmware-realtek` directly without backing up `/lib/firmware/rtl_bt/rtl8822cs_config.bin` first (do not commit proprietary firmware binaries to this repo).
  - Safe extraction command (keeps `.oem.bak` rollback backups):
    ```bash
    mkdir -p /tmp/rtfw && cd /tmp/rtfw
    apt-get download firmware-realtek
    dpkg-deb -x firmware-realtek_*.deb .
    sudo cp -n /lib/firmware/rtl_bt/rtl8822cs_fw.bin /lib/firmware/rtl_bt/rtl8822cs_fw.bin.oem.bak
    sudo cp -n /lib/firmware/rtl_bt/rtl8822cs_config.bin /lib/firmware/rtl_bt/rtl8822cs_config.bin.oem.bak
    sudo cp usr/lib/firmware/rtl_bt/rtl8822cs_fw.bin /lib/firmware/rtl_bt/rtl8822cs_fw.bin
    ```
  - **Post-reboot result (with `serial0-0/power/control` back at default `auto`):**
    - `dmesg` loads `fw version 0xb5d66dcb` cleanly with zero BT errors.
    - `org.bluez.Battery1.Percentage` now reports properly (`97%`).
    - Remote reconnects automatically in Kodi 22 and navigates smoothly without drops or stuck keys.
    - No `serial0-0` runtime-PM udev workaround or `input.conf` / `disable_ertm` hack is required.
- **Login screen note:**
  - `lightdm-gtk-greeter` runs on X11, where `onboard` renders an OSK for mouse/touch input (not navigable via remote arrow keys). For headless/broken-keyboard login or desktop control, use `rootfs/input/jmsd200a-webremote.py` (`http://<STB_IP>:8765/`, Desktop mode).
