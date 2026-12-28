# Input, Remote, OSK & Mobile Navigation Plan (`JMSD200A` Linux)

> Covers **IR receiver (`rc0`)**, **Jio BLE Remote (`1d5a:c081` / `c082`)**, **On-Screen Keyboard (OSK)**, and **lightweight mobile phone navigation** (without KDE Connect / KF6 bloat).

---

## 1. Ready Now (Zero Bloat, Zero Kernel Rebuild)

### A. Lightweight Phone Web Remote (`rootfs/input/jmsd200a-webremote.py`)
Replaces KDE Connect (~`150–300 MB` of KF6/Qt deps) with **one ~`200`-line Python 3 stdlib script** using `/dev/uinput` (`CONFIG_INPUT_UINPUT=m` is already built for `7.3.9-jmsc200a-b3`):
- Works identically across **LXQt Wayland (`labwc`), Xorg, AND Kodi** (real kernel input events).
- Open `http://jmsd200a.local:8765` (or `http://<STB_IP>:8765`) on **any phone browser** — zero app install needed.
- Includes **D-pad** (`Up/Down/Left/Right/OK/Back/Home/Menu`), **touchpad** (drag move, tap click, right-click, scroll), **media/volume keys**, and **real phone keyboard text entry**.
- Optional `--token SECRET` query auth (`?t=SECRET`).

Install on booted Linux:
```bash
sudo install -D -m 755 rootfs/input/jmsd200a-webremote.py /usr/local/sbin/jmsd200a-webremote.py
sudo install -D -m 644 rootfs/input/jmsd200a-webremote.service /etc/systemd/system/jmsd200a-webremote.service
sudo systemctl daemon-reload
sudo systemctl enable --now jmsd200a-webremote.service
```

*(For **Kodi 22** specifically, **Kore** or **Yatse** on Android connects straight to Kodi's built-in HTTP/WebSocket remote with zero extra STB packages.)*

### B. On-Screen Keyboard (OSK)
- **LXQt Wayland (`labwc`):** **`wvkbd`** (`wvkbd-mobintl`, tiny ~`150 KB` wlroots virtual keyboard, zero GTK/Qt deps):
  ```bash
  sudo apt update && sudo apt install -y wvkbd
  # Toggle on demand from panel shortcut / keybind:
  pkill -x wvkbd-mobintl || wvkbd-mobintl -L 260 &
  ```
- **Xorg fallback:** `matchbox-keyboard` (tiny) or `onboard`.

---

## 2. Ground-Truth Extracted from Stock Android (`JMSD200A`)

### A. IR Receiver (`GPIOD_5`, `meson-ir`, `rc0`)
Stock Android `/vendor/etc/remote.cfg` uses `work_mode = 0x1` (NEC hardware decode) with **three** NEC key tables:
| File | Android `custom_code` | Linux NEC addr (note LSB order) | Example Keys |
| --- | --- | --- | --- |
| `/vendor/etc/remote.tab1` | `0xfb04` | `0x04` | `0x44`→Up, `0x1D`→Down, `0x1C`→Left, `0x48`→Right, `0x5C`→Enter, `0x1A`→Power, `0x0e`→Mute |
| `/vendor/etc/remote.tab2` | `0xfe01` | `0x01` | `0x19`→Up, `0x1a`→Down, `0x1b`→Left, `0x1c`→Right, `0x1d`→OK, `0x43`→Back, `0x11`→Home, `0x15`→Menu, `0x0e`/`0x0f`→Vol±, `0x10`→Power, `0x58`→Play/Pause |
| `/vendor/etc/remote.tab3` | `0xbd02` | `0x02` | `0xca`→Up, `0xd2`→Down, `0x99`→Left, `0xc1`→Right, `0xce`→OK, `0x45`→Power, `0x80`→Mute |

Note:
- `beta3` kernel has `CONFIG_LIRC` unset (`/dev/lirc0` absent), so stick with `ir-keytable` (`rc0`, `[nec]` protocol).
- Many **TV remotes (like Mi/Redmi TV)** send **BLE** for D-pad/OK and **IR** only for Power/Vol/Mute — test with `sudo ir-keytable -p nec -t` using a known **NEC IR remote** (or universal IR phone blaster app set to NEC/Amlogic).

### B. Jio BLE Remote (`VID:0x1d5a`, `PID:0xc081` / `0xc082`)
From Android `/vendor/etc/remote.txt`, `/vendor/usr/keylayout/Vendor_1d5a_Product_c08{1,2}.kl`, and `dumpsys bluetooth_manager`:
```text
VENDOR_ID:0x1d5a
PRODUCT_ID:0xc081
AUDIOKEY_REPORTID:0x03
AUDIOKEY_VALUE:0x0221
DYNAMIC_BLE:1
START_RADIO:SNTK / STOP_RADIO:SNTK
CMD_REPORTID:0x01
Companion service: com.jio.remote.btserver (HidHostService)
```
**Why it glitched on Linux desktop earlier:**
- `Vendor_1d5a_Product_c081.kl` maps non-desktop Android keycodes (`KEY_OK=353`, `KEY_BACK=158`, `KEY_HOMEPAGE=172`, `KEY_F2=60`→`HOME`, `KEY_HOME=102`→`MENU`, `KEY_F5=63`→`ASSIST`, `KEY_APPSELECT=580`).
- `labwc` / LXQt don't treat `KEY_OK`/`KEY_BACK`/`KEY_HOMEPAGE` as `Return`/`Escape`/`Super` cleanly without a `hwdb` remap or `keyd` / `interception-tools` mapping.
- `CONFIG_UHID=m`, `CONFIG_BT_HIDP=m`, and `CONFIG_HID_GENERIC=y` are already enabled in `7.3.9-jmsc200a-b3`.

---

## 3. Next Live Linux Capture Steps (No Guessing)

When next booted into **Linux** (`7.3.9-jmsc200a-b3`), run:
```bash
# 1. Verify uinput + install web remote
sudo modprobe uinput && ls -l /dev/uinput

# 2. Capture raw IR scancodes (point a known NEC IR remote at STB)
sudo ir-keytable -p nec -t

# 3. Capture Jio BLE remote (1d5a:c081) HID descriptor, MSC_SCAN & keycodes
sudo btmon -w /tmp/jio_ble.btsnoop &
bluetoothctl pairable on && bluetoothctl scan on
# Once paired & connected:
sudo evtest   # pick the Jio remote /dev/input/eventX and press Up/Down/Left/Right/OK/Back/Home/Menu
dmesg | grep -iE 'hid|input|1d5a|bluetooth' | tail -n 30
```
Fill the observed `MSC_SCAN` values into `rootfs/input/61-jmsd200a-ble-remote.hwdb` and install to `/etc/udev/hwdb.d/`.

### HDMI-CEC TV Remote Alternative (Works With Mi/Redmi TV Remote!)
- **Zero kernel rebuild:** Write a tiny `cec-ctl --monitor` → `/dev/uinput` daemon mapping `<User Control Pressed>` (`Up/Down/Left/Right/Select/Exit/Root Menu/Play/Pause`) to standard keyboard events!
- **Next full kernel rebuild:** Enable **`CONFIG_MEDIA_CEC_RC=y`** (and optionally `CONFIG_LIRC=y`) for native kernel `/dev/input` TV remote keys.

---

## 4. Prompt for External Web-Research Agent (If Needed)

> Research mainline Linux (`6.x`/`7.x`, `bluez 5.8x`, `labwc 0.8.x`) support for:
> 1. **`1d5a:c081` / `1d5a:c082` (JioSTB BLE HOGP remote, `SNTK` voice/command report `0x01`/`0x03`, `DYNAMIC_BLE=1`)**: known `udev`/`hwdb` quirks, `hid-generic` vs custom HID quirk (`HID_QUIRK_*`), connection-interval / sleep-reconnect issues on `rtl8822cs` (`btusb`/`hci_uart` H5), and whether `bluez` `input.conf` (`UserspaceHID=true`, `ClassicBondedOnly=false`) fixes phantom/glitched key repeats.
> 2. **Amlogic SC2 `meson-ir` (`fe084040.ir`)** with NEC tables `0xfe01`, `0xfb04`, `0xbd02` under `ir-keytable` TOML format (LSB vs MSB address byte ordering on `rc-core`).
> 3. **`wvkbd-mobintl` on `labwc 0.8.x`** auto-show/toggle tricks (e.g. `SIGUSR2` / panel launcher) and best ultra-lightweight Wayland virtual mouse/remote alternatives.
> Do **not** recommend `CONFIG_LIRC` tricks as mandatory on kernels lacking `CONFIG_LIRC`, and keep all recommendations GPL/FOSS and lightweight for `1.9 GiB` RAM.
