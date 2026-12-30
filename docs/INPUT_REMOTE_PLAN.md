# Input, Remote, OSK & Mobile Navigation Plan (`JMSD200A` Linux)

> Covers **IR receiver (`rc0`)**, **Jio BLE Remote (`1d5a:c081` / `c082`)**, **On-Screen Keyboard (OSK)**, and **lightweight mobile phone navigation** (without KDE Connect / KF6 bloat).

---

## 1. Ready Now (Zero Bloat, Zero Kernel Rebuild)

### A. Lightweight Phone & Desktop Web Remote (`rootfs/input/jmsd200a-webremote.py`)
Replaces KDE Connect (~`150–300 MB` of KF6/Qt deps) with a single zero-dependency Python 3 stdlib script using `/dev/uinput` (`CONFIG_INPUT_UINPUT=m` is already built for `7.3.9-jmsc200a-b3`):
- Works identically across **LightDM login, LXQt Wayland (`labwc`), Xorg, AND Kodi** (real kernel input events).
- Open `http://jmsd200a.local:8765` (or `http://<STB_IP>:8765`) from **any phone or laptop browser** — zero app install needed.
- **Phone mode:** D-pad (`Up/Down/Left/Right/OK/Back/Home/Menu`), touchpad (drag move, tap click, right-click, scroll), media/volume keys, and text entry.
- **Desktop mode (auto-selected on wide fine-pointer screens):** live laptop keyboard + mouse pass-through (`/api/ev` with 114 `KeyboardEvent.code` keys, Pointer Lock relative mouse + drag fallback, vertical/horizontal scroll, shortcut combos, masked password / `+ Enter` text sender, and 5 s watchdog stuck-key protection).
- Optional `--token SECRET` query auth (`?t=SECRET`).

Install on booted Linux:
```bash
sudo install -D -m 755 rootfs/input/jmsd200a-webremote.py /usr/local/sbin/jmsd200a-webremote.py
sudo install -D -m 644 rootfs/input/jmsd200a-webremote.service /etc/systemd/system/jmsd200a-webremote.service
sudo systemctl daemon-reload
sudo systemctl enable --now jmsd200a-webremote.service
```

*(For **Kodi 22** specifically, **Kore** or **Yatse** on Android connects straight to Kodi's built-in HTTP/WebSocket remote with zero extra STB packages.)*

### B. On-Screen Keyboard (OSK) & Virtual Mouse
- **LXQt Wayland (`labwc`):** **`wvkbd`** (`wvkbd-mobintl`, tiny ~`150 KB` wlroots virtual keyboard, zero GTK/Qt deps):
  ```bash
  sudo apt update && sudo apt install -y wvkbd
  # Check if your build supports --auto: wvkbd-mobintl --help
  wvkbd-mobintl --hidden -L 260 &
  # Signal controls: SIGUSR1=hide, SIGUSR2=show, SIGRTMIN=toggle
  pkill -RTMIN wvkbd-mobintl   # bind to a remote key or panel launcher
  ```
  *Note:* `--auto` only responds to clients reporting text focus to the compositor (misses some Xwayland/Qt/Chromium inputs), so keep the `SIGRTMIN` toggle.
- **Xorg fallback:** `matchbox-keyboard` (tiny) or `onboard`.
- **Virtual mouse (only if BLE mouse node doesn't emit pointer moves):** `wlrctl pointer move 20 0` / `wlrctl pointer click left` in `labwc` keybinds, or `evsieve` (GPL, `/dev/uinput`) with a toggle so arrows stay usable — though `jmsd200a-webremote.py` already gives a full phone touchpad.

---

## 2. Ground-Truth Extracted from Stock Android (`JMSD200A`)

### A. IR Receiver (`GPIOD_5`, `meson-ir`, `rc0`)
Stock Android `/vendor/etc/remote.cfg` uses `work_mode = 0x1` (NEC hardware decode) with **three** NEC key tables:
| File | Android `custom_code` | Linux `rc-core` NEC Scancode | Example Keys |
| --- | --- | --- | --- |
| `/vendor/etc/remote.tab1` | `0xfb04` | **NEC** `0x04CC` (`0x04^0xfb=0xff`) | `0x0444`→Up, `0x041d`→Down, `0x041c`→Left, `0x0448`→Right, `0x045c`→Enter, `0x041a`→Power, `0x040e`→Mute |
| `/vendor/etc/remote.tab2` | `0xfe01` | **NEC** `0x01CC` (`0x01^0xfe=0xff`) | `0x0119`→Up, `0x011a`→Down, `0x011b`→Left, `0x011c`→Right, `0x011d`→OK, `0x0143`→Back, `0x0111`→Home, `0x0115`→Menu |
| `/vendor/etc/remote.tab3` | `0xbd02` | **NEC extended** `0x02bdCC` (`0x02^0xbd!=0xff`) | `0x02bdca`→Up, `0x02bdd2`→Down, `0x02bd99`→Left, `0x02bdc1`→Right, `0x02bdce`→OK, `0x02bd45`→Power, `0x02bd80`→Mute |

Starter keymap generated directly from those stock tables: **`rootfs/input/jmsd200a.toml`** (verify live with `sudo ir-keytable -s rc0 -t`, load with `sudo ir-keytable -s rc0 -c -w /etc/rc_keymaps/jmsd200a.toml`, persist via `meson-ir * jmsd200a.toml` in `/etc/rc_maps.cfg`). Note: don't reuse in-tree `0x02bd..` maps (they belong to unrelated remotes).

Note:
- `beta3` kernel has `CONFIG_LIRC` unset (`/dev/lirc0` absent), so stick with `ir-keytable` (`rc0`, `[nec]` protocol).
- Many **TV remotes (like Mi/Redmi TV)** send **BLE** for D-pad/OK and **IR** only for Power/Vol/Mute — test with `sudo ir-keytable -p nec -t` using a known **NEC IR remote** (or universal IR phone blaster app set to NEC/Amlogic).

### B. Jio BLE Remote (`0509:0113` / `0509:0114` — Verified Fixed!)
> **Status:** Actual paired hardware is **`0509:0113`** (sibling keylayout `0509:0114`), **not** `1d5a:c081`/`c082` from `/vendor/etc/remote.txt`. See [BLE_REMOTE_RESEARCH_HANDOFF.md](BLE_REMOTE_RESEARCH_HANDOFF.md) Section 6 for the full verified root cause and fix:
> - **Keymap:** `rootfs/input/61-jmsd200a-ble-remote.hwdb` (`KEYBOARD_KEY_c0041=enter`, installed automatically by `02b_build_image_chroot.sh`).
> - **BT Firmware fix (stops drops & stuck keys):** replace only `/lib/firmware/rtl_bt/rtl8822cs_fw.bin` with Debian `firmware-realtek 20250410-2` (`0xb5d66dcb`), keeping the unit-specific 84-byte `rtl8822cs_config.bin` (do not commit proprietary firmware binaries).

Legacy Android `/vendor/etc/remote.txt` notes (kept for reference only):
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
**Key research findings (mainline Linux / BlueZ 5.8x):**
- `1d5a:c081` is a generic **G20-family** BLE HOGP ID (typically exposes separate keyboard & mouse input nodes). No `1d5a` quirk exists in mainline `hid-ids.h`/`hid-quirks.c` or `60-keyboard.hwdb` — **start with `hid-generic`; do NOT write a custom `HID_QUIRK_*`**.
- **Voice mic:** Do not expect a PipeWire microphone (`0x01`/`0x03` vendor hidraw reports, unknown codec).
- **BlueZ `input.conf`:** Do **not** set `ClassicBondedOnly=false` (classic HID only, lowers security). `UserspaceHID=true` is already default for BLE HOGP; **`UserspaceHID=persist`** is worth testing so the input node survives sleep.
- **Glitched repeats:** Most likely a lost/delayed key release over a link drop — confirm with `sudo btmon -w remote.snoop` + `sudo evtest` before tweaking BlueZ `[LE]` intervals. To soften repeats on `labwc`, add to `~/.config/labwc/rc.xml`:
  ```xml
  <keyboard><repeatRate>20</repeatRate><repeatDelay>600</repeatDelay></keyboard>
  ```
- **Kernel already verified:** `CONFIG_UHID=m`, `CONFIG_BT_HIDP=m`, `CONFIG_HID_GENERIC=y`, `CONFIG_INPUT_UINPUT=m` (`btusb` is irrelevant since BT uses UART H5).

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
