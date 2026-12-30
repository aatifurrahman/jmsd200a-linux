#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Zero-dependency phone & desktop web remote for JMSD200A Linux (Wayland, Xorg & Kodi).

Serves a lightweight HTTP UI with:
  - Phone mode: mobile-first D-pad, media controller, touchpad, and text input bar.
  - Desktop mode: live laptop keyboard + mouse pass-through (Pointer Lock +
    drag fallback), shortcut buttons, scroll wheel, clipboard/text sender, and
    automatic stuck-key protection.

Injects real Linux input events via /dev/uinput. Requires only Python 3 stdlib
(no KDE Connect, Qt, GTK, or pip packages).

Usage:
  sudo modprobe uinput
  sudo python3 /usr/local/sbin/jmsd200a-webremote.py --port 8765
  # Optional shared-secret token:
  sudo python3 /usr/local/sbin/jmsd200a-webremote.py --port 8765 --token MYSECRET
"""

import argparse
import fcntl
import hmac
import http.server
import json
import os
import struct
import threading
import time
import urllib.parse

# Linux input/uinput constants (stable ABI across arm64 & x86_64)
EV_SYN = 0x00
EV_KEY = 0x01
EV_REL = 0x02
SYN_REPORT = 0x00
REL_X = 0x00
REL_Y = 0x01
REL_HWHEEL = 0x06
REL_WHEEL = 0x08
BUS_VIRTUAL = 0x06

UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_SET_RELBIT = 0x40045566
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502

BTN_LEFT = 0x110
BTN_RIGHT = 0x111
BTN_MIDDLE = 0x112
MOUSE_BTNS = {0: BTN_LEFT, 1: BTN_MIDDLE, 2: BTN_RIGHT}

# Named keys (backward-compatible with v1 remote buttons + full desktop keyboard)
KEYS = {
    "ESC": 1, "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11,
    "MINUS": 12, "EQUAL": 13, "BACKSPACE": 14, "TAB": 15,
    "Q": 16, "W": 17, "E": 18, "R": 19, "T": 20, "Y": 21, "U": 22, "I": 23, "O": 24, "P": 25,
    "LBRACE": 26, "RBRACE": 27, "ENTER": 28, "LCTRL": 29,
    "A": 30, "S": 31, "D": 32, "F": 33, "G": 34, "H": 35, "J": 36, "K": 37, "L": 38,
    "SEMICOLON": 39, "APOSTROPHE": 40, "GRAVE": 41, "LSHIFT": 42, "BACKSLASH": 43,
    "Z": 44, "X": 45, "C": 46, "V": 47, "B": 48, "N": 49, "M": 50,
    "COMMA": 51, "DOT": 52, "SLASH": 53, "RSHIFT": 54, "KPASTERISK": 55,
    "LALT": 56, "SPACE": 57, "CAPSLOCK": 58,
    "F1": 59, "F2": 60, "F3": 61, "F4": 62, "F5": 63, "F6": 64,
    "F7": 65, "F8": 66, "F9": 67, "F10": 68, "NUMLOCK": 69, "SCROLLLOCK": 70,
    "KP7": 71, "KP8": 72, "KP9": 73, "KPMINUS": 74,
    "KP4": 75, "KP5": 76, "KP6": 77, "KPPLUS": 78,
    "KP1": 79, "KP2": 80, "KP3": 81, "KP0": 82, "KPDOT": 83,
    "F11": 87, "F12": 88, "KPENTER": 96, "RCTRL": 97, "KPSLASH": 98,
    "SYSRQ": 99, "RALT": 100,
    "KEY_HOME": 102, "UP": 103, "PAGEUP": 104, "LEFT": 105, "RIGHT": 106,
    "END": 107, "DOWN": 108, "PAGEDOWN": 109, "INSERT": 110, "DELETE": 111,
    "MUTE": 113, "VOLDOWN": 114, "VOLUP": 115, "POWER": 116, "PAUSE": 119,
    "LMETA": 125, "RMETA": 126, "MENU": 127,
    "BACK": 158, "NEXT": 163, "PLAYPAUSE": 164, "PREV": 165, "STOP": 166,
    "REWIND": 168, "HOME": 172, "FASTFWD": 208,
}

# Browser KeyboardEvent.code -> Linux evdev key code
JS_CODE_MAP = {
    "Escape": KEYS["ESC"],
    "Digit1": KEYS["1"], "Digit2": KEYS["2"], "Digit3": KEYS["3"], "Digit4": KEYS["4"],
    "Digit5": KEYS["5"], "Digit6": KEYS["6"], "Digit7": KEYS["7"], "Digit8": KEYS["8"],
    "Digit9": KEYS["9"], "Digit0": KEYS["0"],
    "Minus": KEYS["MINUS"], "Equal": KEYS["EQUAL"], "Backspace": KEYS["BACKSPACE"],
    "Tab": KEYS["TAB"],
    "KeyQ": KEYS["Q"], "KeyW": KEYS["W"], "KeyE": KEYS["E"], "KeyR": KEYS["R"],
    "KeyT": KEYS["T"], "KeyY": KEYS["Y"], "KeyU": KEYS["U"], "KeyI": KEYS["I"],
    "KeyO": KEYS["O"], "KeyP": KEYS["P"],
    "BracketLeft": KEYS["LBRACE"], "BracketRight": KEYS["RBRACE"],
    "Enter": KEYS["ENTER"], "ControlLeft": KEYS["LCTRL"],
    "KeyA": KEYS["A"], "KeyS": KEYS["S"], "KeyD": KEYS["D"], "KeyF": KEYS["F"],
    "KeyG": KEYS["G"], "KeyH": KEYS["H"], "KeyJ": KEYS["J"], "KeyK": KEYS["K"],
    "KeyL": KEYS["L"],
    "Semicolon": KEYS["SEMICOLON"], "Quote": KEYS["APOSTROPHE"], "Backquote": KEYS["GRAVE"],
    "ShiftLeft": KEYS["LSHIFT"], "Backslash": KEYS["BACKSLASH"], "IntlBackslash": KEYS["BACKSLASH"],
    "KeyZ": KEYS["Z"], "KeyX": KEYS["X"], "KeyC": KEYS["C"], "KeyV": KEYS["V"],
    "KeyB": KEYS["B"], "KeyN": KEYS["N"], "KeyM": KEYS["M"],
    "Comma": KEYS["COMMA"], "Period": KEYS["DOT"], "Slash": KEYS["SLASH"],
    "ShiftRight": KEYS["RSHIFT"], "NumpadMultiply": KEYS["KPASTERISK"],
    "AltLeft": KEYS["LALT"], "Space": KEYS["SPACE"], "CapsLock": KEYS["CAPSLOCK"],
    "F1": KEYS["F1"], "F2": KEYS["F2"], "F3": KEYS["F3"], "F4": KEYS["F4"],
    "F5": KEYS["F5"], "F6": KEYS["F6"], "F7": KEYS["F7"], "F8": KEYS["F8"],
    "F9": KEYS["F9"], "F10": KEYS["F10"], "NumLock": KEYS["NUMLOCK"], "ScrollLock": KEYS["SCROLLLOCK"],
    "Numpad7": KEYS["KP7"], "Numpad8": KEYS["KP8"], "Numpad9": KEYS["KP9"],
    "NumpadSubtract": KEYS["KPMINUS"],
    "Numpad4": KEYS["KP4"], "Numpad5": KEYS["KP5"], "Numpad6": KEYS["KP6"],
    "NumpadAdd": KEYS["KPPLUS"],
    "Numpad1": KEYS["KP1"], "Numpad2": KEYS["KP2"], "Numpad3": KEYS["KP3"],
    "Numpad0": KEYS["KP0"], "NumpadDecimal": KEYS["KPDOT"],
    "F11": KEYS["F11"], "F12": KEYS["F12"],
    "NumpadEnter": KEYS["KPENTER"], "ControlRight": KEYS["RCTRL"],
    "NumpadDivide": KEYS["KPSLASH"], "PrintScreen": KEYS["SYSRQ"],
    "AltRight": KEYS["RALT"], "Pause": KEYS["PAUSE"],
    "Home": KEYS["KEY_HOME"], "ArrowUp": KEYS["UP"], "PageUp": KEYS["PAGEUP"],
    "ArrowLeft": KEYS["LEFT"], "ArrowRight": KEYS["RIGHT"],
    "End": KEYS["END"], "ArrowDown": KEYS["DOWN"], "PageDown": KEYS["PAGEDOWN"],
    "Insert": KEYS["INSERT"], "Delete": KEYS["DELETE"],
    "MetaLeft": KEYS["LMETA"], "MetaRight": KEYS["RMETA"], "ContextMenu": KEYS["MENU"],
    "AudioVolumeMute": KEYS["MUTE"], "AudioVolumeDown": KEYS["VOLDOWN"], "AudioVolumeUp": KEYS["VOLUP"],
    "MediaPlayPause": KEYS["PLAYPAUSE"], "MediaTrackNext": KEYS["NEXT"],
    "MediaTrackPrevious": KEYS["PREV"], "MediaStop": KEYS["STOP"],
    "BrowserBack": KEYS["BACK"], "BrowserHome": KEYS["HOME"],
}

# Printable ASCII -> (KEY_NAME, needs_shift)
ASCII_MAP = {
    " ": ("SPACE", False), "\n": ("ENTER", False), "\t": ("TAB", False),
    "-": ("MINUS", False), "_": ("MINUS", True), "=": ("EQUAL", False), "+": ("EQUAL", True),
    "[": ("LBRACE", False), "{": ("LBRACE", True), "]": ("RBRACE", False), "}": ("RBRACE", True),
    ";": ("SEMICOLON", False), ":": ("SEMICOLON", True), "'": ("APOSTROPHE", False), '"': ("APOSTROPHE", True),
    "`": ("GRAVE", False), "~": ("GRAVE", True), "\\": ("BACKSLASH", False), "|": ("BACKSLASH", True),
    ",": ("COMMA", False), "<": ("COMMA", True), ".": ("DOT", False), ">": ("DOT", True),
    "/": ("SLASH", False), "?": ("SLASH", True),
    "!": ("1", True), "@": ("2", True), "#": ("3", True), "$": ("4", True), "%": ("5", True),
    "^": ("6", True), "&": ("7", True), "*": ("8", True), "(": ("9", True), ")": ("0", True),
}
for _ch in "abcdefghijklmnopqrstuvwxyz":
    ASCII_MAP[_ch] = (_ch.upper(), False)
    ASCII_MAP[_ch.upper()] = (_ch.upper(), True)
for _ch in "0123456789":
    ASCII_MAP[_ch] = (_ch, False)

# Legacy struct uinput_user_dev (fixed 1116 bytes on LP64 & ILP32 Linux)
UINPUT_USER_DEV_FMT = "80sHHHHi" + ("i" * 64) * 4
HELD_WATCHDOG_SEC = 5.0


class UInputDevice:
    def __init__(self, name: str = "jmsd200a-webremote"):
        self.lock = threading.Lock()
        self.held_keys: set[int] = set()
        self.held_btns: set[int] = set()
        self.last_active = time.monotonic()
        self._stop = threading.Event()
        self.fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
        fcntl.ioctl(self.fd, UI_SET_EVBIT, EV_KEY)
        fcntl.ioctl(self.fd, UI_SET_EVBIT, EV_REL)
        for code in set(KEYS.values()):
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, code)
        for btn in (BTN_LEFT, BTN_RIGHT, BTN_MIDDLE):
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, btn)
        for rel in (REL_X, REL_Y, REL_WHEEL, REL_HWHEEL):
            fcntl.ioctl(self.fd, UI_SET_RELBIT, rel)
        dev = struct.pack(
            UINPUT_USER_DEV_FMT,
            name.encode("utf-8")[:79],
            BUS_VIRTUAL,
            0x1D5A,
            0x9001,
            2,
            0,
            *([0] * 256),
        )
        os.write(self.fd, dev)
        fcntl.ioctl(self.fd, UI_DEV_CREATE)
        time.sleep(0.15)
        self._watchdog = threading.Thread(target=self._watchdog_loop, daemon=True)
        self._watchdog.start()

    def _emit(self, ev_type: int, code: int, value: int) -> None:
        os.write(self.fd, struct.pack("llHHi", 0, 0, ev_type, code, value))

    def _syn(self) -> None:
        self._emit(EV_SYN, SYN_REPORT, 0)

    def _watchdog_loop(self) -> None:
        while not self._stop.wait(1.0):
            with self.lock:
                if (self.held_keys or self.held_btns) and (
                    time.monotonic() - self.last_active > HELD_WATCHDOG_SEC
                ):
                    self._release_all_locked()

    def _release_all_locked(self) -> None:
        dirty = False
        for code in list(self.held_keys):
            self._emit(EV_KEY, code, 0)
            dirty = True
        self.held_keys.clear()
        for btn in list(self.held_btns):
            self._emit(EV_KEY, btn, 0)
            dirty = True
        self.held_btns.clear()
        if dirty:
            self._syn()

    def release_all(self) -> None:
        with self.lock:
            self._release_all_locked()

    def touch(self) -> None:
        with self.lock:
            self.last_active = time.monotonic()

    def key_state(self, code: int, down: bool) -> None:
        with self.lock:
            self.last_active = time.monotonic()
            if down:
                if code not in self.held_keys:
                    self._emit(EV_KEY, code, 1)
                    self._syn()
                    self.held_keys.add(code)
            else:
                if code in self.held_keys:
                    self.held_keys.discard(code)
                self._emit(EV_KEY, code, 0)
                self._syn()

    def btn_state(self, btn: int, down: bool) -> None:
        with self.lock:
            self.last_active = time.monotonic()
            if down:
                if btn not in self.held_btns:
                    self._emit(EV_KEY, btn, 1)
                    self._syn()
                    self.held_btns.add(btn)
            else:
                if btn in self.held_btns:
                    self.held_btns.discard(btn)
                self._emit(EV_KEY, btn, 0)
                self._syn()

    def tap_key(self, code: int, shift: bool = False) -> None:
        with self.lock:
            self.last_active = time.monotonic()
            if shift:
                self._emit(EV_KEY, KEYS["LSHIFT"], 1)
                self._syn()
            self._emit(EV_KEY, code, 1)
            self._syn()
            self._emit(EV_KEY, code, 0)
            self._syn()
            if shift:
                self._emit(EV_KEY, KEYS["LSHIFT"], 0)
                self._syn()

    def combo(self, codes: list[int]) -> None:
        with self.lock:
            self.last_active = time.monotonic()
            for c in codes:
                self._emit(EV_KEY, c, 1)
                self._syn()
            for c in reversed(codes):
                self._emit(EV_KEY, c, 0)
                self._syn()

    def move(self, dx: int, dy: int) -> None:
        with self.lock:
            self.last_active = time.monotonic()
            if dx:
                self._emit(EV_REL, REL_X, int(dx))
            if dy:
                self._emit(EV_REL, REL_Y, int(dy))
            if dx or dy:
                self._syn()

    def wheel(self, dy: int = 0, dx: int = 0) -> None:
        with self.lock:
            self.last_active = time.monotonic()
            if dy:
                self._emit(EV_REL, REL_WHEEL, int(dy))
            if dx:
                self._emit(EV_REL, REL_HWHEEL, int(dx))
            if dy or dx:
                self._syn()

    def type_text(self, text: str) -> int:
        sent = 0
        for ch in text[:512]:
            mapping = ASCII_MAP.get(ch)
            if not mapping:
                continue
            name, shift = mapping
            self.tap_key(KEYS[name], shift=shift)
            sent += 1
        return sent

    def close(self) -> None:
        self._stop.set()
        try:
            self.release_all()
        except OSError:
            pass
        try:
            fcntl.ioctl(self.fd, UI_DEV_DESTROY)
        finally:
            os.close(self.fd)


HTML = r"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<title>JMSD200A Remote</title>
<style>
  :root {
    color-scheme: dark;
    --bg: #0d1117;
    --surface: #161b22;
    --border: #30363d;
    --text: #e6edf3;
    --muted: #8b949e;
    --accent: #1f6feb;
    --accent-hi: #388bfd;
    --active: #4fdbc8;
    --danger: #f85149;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    font-family: system-ui, -apple-system, sans-serif;
    background: var(--bg);
    color: var(--text);
    touch-action: manipulation;
  }
  .wrap { max-width: 920px; margin: 0 auto; padding: 12px; display: flex; flex-direction: column; gap: 10px; }
  .wrap.phone-only { max-width: 440px; }
  header { display: flex; align-items: center; justify-content: space-between; gap: 10px; flex-wrap: wrap; }
  h1 { font-size: 15px; margin: 0; color: var(--muted); font-weight: 600; }
  .tabs { display: flex; gap: 4px; background: var(--surface); border: 1px solid var(--border); border-radius: 10px; padding: 3px; }
  .tab {
    padding: 6px 14px; border: 0; border-radius: 7px; background: transparent;
    color: var(--muted); font-size: 13px; font-weight: 600; cursor: pointer;
  }
  .tab.on { background: var(--accent); color: #fff; }
  .row { display: flex; gap: 8px; flex-wrap: wrap; }
  button.btn {
    flex: 1; min-width: 58px; padding: 12px 8px; border: 1px solid var(--border);
    border-radius: 10px; background: var(--surface); color: #f0f6fc;
    font-size: 14px; font-weight: 600; cursor: pointer;
  }
  button.btn:hover { border-color: #58a6ff; }
  button.btn:active { background: var(--accent); border-color: var(--accent-hi); }
  button.btn.sm { padding: 8px 10px; font-size: 12px; flex: 0 1 auto; min-width: 0; }
  button.btn.ok { background: var(--accent); border-color: var(--accent-hi); }
  button.btn.warn { border-color: #7d2e2b; color: #ffa198; }
  button.btn.warn:active { background: var(--danger); color: #fff; }
  .pad {
    height: 180px; background: var(--surface); border: 1px dashed var(--border);
    border-radius: 14px; display: flex; align-items: center; justify-content: center;
    color: #6e7681; touch-action: none; user-select: none;
  }
  .desk-pad {
    height: 280px; background: var(--surface); border: 2px dashed var(--border);
    border-radius: 14px; display: flex; flex-direction: column; align-items: center;
    justify-content: center; gap: 8px; padding: 18px; text-align: center;
    color: var(--muted); user-select: none; outline: none; cursor: crosshair;
    transition: border-color .15s, box-shadow .15s;
  }
  .desk-pad:focus, .desk-pad.kbd-on {
    border-style: solid; border-color: var(--active);
    box-shadow: 0 0 0 3px rgba(79,219,200,.18);
  }
  .desk-pad.locked {
    border-color: var(--accent-hi); background: #101d2e;
    box-shadow: 0 0 0 3px rgba(56,139,253,.28);
  }
  .desk-pad strong { color: var(--text); font-size: 16px; }
  .desk-pad small { font-size: 12px; line-height: 1.45; max-width: 480px; }
  .bar {
    display: flex; align-items: center; justify-content: space-between;
    gap: 10px; flex-wrap: wrap; font-size: 12px; color: var(--muted);
    background: var(--surface); border: 1px solid var(--border); border-radius: 10px; padding: 8px 12px;
  }
  .pill { display: inline-flex; align-items: center; gap: 6px; font-weight: 600; color: var(--text); }
  .dot { width: 8px; height: 8px; border-radius: 50%; background: #6e7681; }
  .dot.on { background: var(--active); }
  .dot.lock { background: var(--accent-hi); }
  .ctrl { display: inline-flex; align-items: center; gap: 6px; }
  .ctrl input[type="range"] { width: 96px; accent-color: var(--active); }
  form.txtbar { display: flex; gap: 8px; align-items: center; }
  input[type="text"], input[type="password"] {
    flex: 1; min-width: 0; padding: 11px 12px; border-radius: 10px;
    border: 1px solid var(--border); background: var(--bg); color: #f0f6fc; font-size: 14px;
  }
  .hidden { display: none !important; }
  label.chk { display: inline-flex; align-items: center; gap: 4px; font-size: 12px; color: var(--muted); white-space: nowrap; }
</style>
</head>
<body>
<div id="wrap" class="wrap">
  <header>
    <h1>JMSD200A Linux Remote</h1>
    <div class="tabs" role="tablist">
      <button id="tabPhone" class="tab" type="button" onclick="setMode('phone')">Phone</button>
      <button id="tabDesk" class="tab" type="button" onclick="setMode('desktop')">Desktop</button>
    </div>
  </header>

  <!-- DESKTOP MODE -->
  <section id="viewDesk" class="hidden" style="display:flex;flex-direction:column;gap:10px">
    <div class="bar">
      <span class="pill"><span id="statusDot" class="dot"></span><span id="statusTxt">Idle — click pad below to control STB</span></span>
      <span id="heldTxt">Held: none</span>
      <span class="ctrl">
        <label for="sens">Speed</label>
        <input id="sens" type="range" min="0.4" max="3.0" step="0.1" value="1.2">
        <span id="sensVal">1.2x</span>
      </span>
      <label class="chk"><input id="natScroll" type="checkbox">Natural scroll</label>
    </div>

    <div id="deskPad" class="desk-pad" tabindex="0">
      <strong id="padTitle">Click for Live Keyboard + Mouse</strong>
      <small id="padHint">Double-click (or use the button below) to lock the mouse cursor for full relative movement, clicks, and scrolling. Press <b>Esc</b> to unlock the mouse. All keys (arrows, Ctrl, Alt, Tab, F1–F12) are forwarded live while focused.</small>
      <div class="row" style="margin-top:6px">
        <button class="btn sm ok" type="button" onclick="event.stopPropagation(); lockMouse()">Lock Mouse + Keyboard</button>
        <button class="btn sm" type="button" onclick="event.stopPropagation(); focusPad()">Keyboard Only</button>
        <button class="btn sm warn" type="button" onclick="event.stopPropagation(); releaseAll()">Release All Keys</button>
      </div>
    </div>

    <div class="row">
      <button class="btn sm" type="button" onclick="k('ESC')">Esc</button>
      <button class="btn sm" type="button" onclick="k('TAB')">Tab</button>
      <button class="btn sm" type="button" onclick="combo(['LMETA'])">Super</button>
      <button class="btn sm" type="button" onclick="combo(['LALT','TAB'])">Alt+Tab</button>
      <button class="btn sm" type="button" onclick="combo(['LALT','F4'])">Alt+F4</button>
      <button class="btn sm" type="button" onclick="combo(['LCTRL','LALT','T'])">Terminal</button>
      <button class="btn sm" type="button" onclick="combo(['LCTRL','C'])">Ctrl+C</button>
      <button class="btn sm" type="button" onclick="combo(['LCTRL','V'])">Ctrl+V</button>
      <button class="btn sm" type="button" onclick="k('BACK')">Back</button>
      <button class="btn sm" type="button" onclick="k('HOME')">Home</button>
    </div>

    <form class="txtbar" onsubmit="return sendText('deskTxt', 'deskEnter')">
      <input id="deskTxt" type="text" placeholder="Type or paste text (URLs, login passwords)..." autocomplete="off">
      <label class="chk"><input id="deskMask" type="checkbox" onchange="toggleMask()">Hide</label>
      <label class="chk"><input id="deskEnter" type="checkbox">+ Enter</label>
      <button class="btn ok" type="submit" style="flex:0 0 84px">Send</button>
    </form>

    <div class="row">
      <button class="btn sm" type="button" onclick="k('REWIND')">-10s</button>
      <button class="btn sm" type="button" onclick="k('PLAYPAUSE')">Play/Pause</button>
      <button class="btn sm" type="button" onclick="k('FASTFWD')">+10s</button>
      <button class="btn sm" type="button" onclick="k('VOLDOWN')">Vol -</button>
      <button class="btn sm" type="button" onclick="k('MUTE')">Mute</button>
      <button class="btn sm" type="button" onclick="k('VOLUP')">Vol +</button>
      <button class="btn sm" type="button" onclick="k('MENU')">Menu</button>
    </div>
  </section>

  <!-- PHONE MODE -->
  <section id="viewPhone" class="hidden" style="display:flex;flex-direction:column;gap:10px">
    <div class="row">
      <button class="btn" type="button" onclick="k('BACK')">Back</button>
      <button class="btn" type="button" onclick="k('HOME')">Home</button>
      <button class="btn" type="button" onclick="k('MENU')">Menu</button>
    </div>
    <div class="row"><button class="btn" type="button" onclick="k('UP')">&#9650;</button></div>
    <div class="row">
      <button class="btn" type="button" onclick="k('LEFT')">&#9664;</button>
      <button class="btn ok" type="button" onclick="k('ENTER')">OK</button>
      <button class="btn" type="button" onclick="k('RIGHT')">&#9654;</button>
    </div>
    <div class="row"><button class="btn" type="button" onclick="k('DOWN')">&#9660;</button></div>
    <div class="row">
      <button class="btn" type="button" onclick="k('REWIND')">-10s</button>
      <button class="btn" type="button" onclick="k('PLAYPAUSE')">Play/Pause</button>
      <button class="btn" type="button" onclick="k('FASTFWD')">+10s</button>
    </div>
    <div class="row">
      <button class="btn" type="button" onclick="k('VOLDOWN')">Vol -</button>
      <button class="btn" type="button" onclick="k('MUTE')">Mute</button>
      <button class="btn" type="button" onclick="k('VOLUP')">Vol +</button>
    </div>
    <div id="pad" class="pad">Touchpad (drag move, tap click)</div>
    <div class="row">
      <button class="btn" type="button" onclick="k('BTN_LEFT')">Left Click</button>
      <button class="btn" type="button" onclick="k('BTN_RIGHT')">Right Click</button>
      <button class="btn" type="button" onclick="w(1)">Scr &#9650;</button>
      <button class="btn" type="button" onclick="w(-1)">Scr &#9660;</button>
    </div>
    <form class="txtbar" onsubmit="return sendText('txt')">
      <input id="txt" type="text" placeholder="Type text to send to STB..." autocomplete="off">
      <button class="btn" type="submit" style="flex:0 0 80px">Send</button>
    </form>
    <div class="row">
      <button class="btn" type="button" onclick="k('BACKSPACE')">Bksp</button>
      <button class="btn" type="button" onclick="k('TAB')">Tab</button>
      <button class="btn" type="button" onclick="k('ESC')">Esc</button>
      <button class="btn" type="button" onclick="k('ENTER')">Enter</button>
    </div>
  </section>
</div>
<script>
const tok = new URLSearchParams(location.search).get('t') || '';
const qs = tok ? '?t=' + encodeURIComponent(tok) : '';
const post = (p, b) => fetch(p + qs, {
  method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify(b), keepalive: true
}).catch(() => {});
const k = name => post('/api/key', {name});
const w = dy => post('/api/wheel', {delta: dy});
const combo = keys => post('/api/combo', {keys});
const ev = body => post('/api/ev', body);

function sendText(inputId, enterId) {
  const el = document.getElementById(inputId);
  if (el.value) {
    post('/api/text', {text: el.value + (enterId && document.getElementById(enterId).checked ? '\n' : '')});
    el.value = '';
  } else if (enterId && document.getElementById(enterId).checked) {
    k('ENTER');
  }
  return false;
}

function toggleMask() {
  const el = document.getElementById('deskTxt');
  el.type = document.getElementById('deskMask').checked ? 'password' : 'text';
}

// Mode switcher (auto-picks Desktop on wide fine-pointer screens)
const wrap = document.getElementById('wrap');
const tabPhone = document.getElementById('tabPhone');
const tabDesk = document.getElementById('tabDesk');
const viewPhone = document.getElementById('viewPhone');
const viewDesk = document.getElementById('viewDesk');
let mode = localStorage.getItem('wr_mode') ||
  (window.matchMedia('(min-width: 720px) and (pointer: fine)').matches ? 'desktop' : 'phone');

function setMode(m) {
  if (m !== mode) releaseAll();
  mode = m;
  localStorage.setItem('wr_mode', m);
  const isDesk = m === 'desktop';
  viewDesk.classList.toggle('hidden', !isDesk);
  viewPhone.classList.toggle('hidden', isDesk);
  tabDesk.classList.toggle('on', isDesk);
  tabPhone.classList.toggle('on', !isDesk);
  wrap.classList.toggle('phone-only', !isDesk);
}
setMode(mode);

// Phone touchpad
let lx = null, ly = null, moved = false, pendingX = 0, pendingY = 0, timer = null;
const flush = () => {
  timer = null;
  if (pendingX || pendingY) {
    post('/api/move', {dx: Math.round(pendingX), dy: Math.round(pendingY)});
    pendingX = 0; pendingY = 0;
  }
};
const pad = document.getElementById('pad');
pad.addEventListener('touchstart', e => {
  const t = e.touches[0]; lx = t.clientX; ly = t.clientY; moved = false;
}, {passive: true});
pad.addEventListener('touchmove', e => {
  e.preventDefault();
  const t = e.touches[0];
  const dx = (t.clientX - lx) * 1.6, dy = (t.clientY - ly) * 1.6;
  lx = t.clientX; ly = t.clientY;
  if (Math.abs(dx) + Math.abs(dy) > 1.5) moved = true;
  pendingX += dx; pendingY += dy;
  if (!timer) timer = setTimeout(flush, 25);
}, {passive: false});
pad.addEventListener('touchend', () => {
  if (!moved) k('BTN_LEFT');
  lx = null; ly = null;
});

// Desktop live capture
const deskPad = document.getElementById('deskPad');
const statusDot = document.getElementById('statusDot');
const statusTxt = document.getElementById('statusTxt');
const heldTxt = document.getElementById('heldTxt');
const padTitle = document.getElementById('padTitle');
const sensEl = document.getElementById('sens');
const sensVal = document.getElementById('sensVal');
const natScrollEl = document.getElementById('natScroll');

sensEl.value = localStorage.getItem('wr_sens') || '1.2';
sensVal.textContent = Number(sensEl.value).toFixed(1) + 'x';
sensEl.addEventListener('input', () => {
  sensVal.textContent = Number(sensEl.value).toFixed(1) + 'x';
  localStorage.setItem('wr_sens', sensEl.value);
});
natScrollEl.checked = localStorage.getItem('wr_nat_scroll') === '1';
natScrollEl.addEventListener('change', () => {
  localStorage.setItem('wr_nat_scroll', natScrollEl.checked ? '1' : '0');
});

const held = new Set();
let deskActive = false;
let mouseLocked = false;
let dragLast = null;
let mvX = 0, mvY = 0, mvTimer = null;
let whY = 0, whX = 0, whTimer = null;

function updateStatus() {
  const names = Array.from(held);
  heldTxt.textContent = 'Held: ' + (names.length ? names.join(', ') : 'none');
  deskPad.classList.toggle('locked', mouseLocked);
  deskPad.classList.toggle('kbd-on', deskActive && !mouseLocked);
  if (mouseLocked) {
    statusDot.className = 'dot lock';
    statusTxt.textContent = 'Mouse + Keyboard Locked (Esc unlocks mouse)';
    padTitle.textContent = 'Controlling STB — Move mouse, click, scroll, type';
  } else if (deskActive) {
    statusDot.className = 'dot on';
    statusTxt.textContent = 'Keyboard Active (drag pad for mouse, click outside to stop)';
    padTitle.textContent = 'Keyboard Active — Type directly to STB';
  } else {
    statusDot.className = 'dot';
    statusTxt.textContent = 'Idle — click pad below to control STB';
    padTitle.textContent = 'Click for Live Keyboard + Mouse';
  }
}

function flushDeskMove() {
  mvTimer = null;
  const dx = Math.trunc(mvX), dy = Math.trunc(mvY);
  if (dx || dy) {
    mvX -= dx; mvY -= dy;
    ev({t: 'mv', dx, dy});
  }
}

function flushDeskWheel() {
  whTimer = null;
  const dy = Math.trunc(whY), dx = Math.trunc(whX);
  if (dy || dx) {
    whY -= dy; whX -= dx;
    ev({t: 'wh', dy, dx});
  }
}

function focusPad() {
  deskPad.focus();
  deskActive = true;
  updateStatus();
}

function lockMouse() {
  deskPad.focus();
  deskActive = true;
  if (deskPad.requestPointerLock) {
    try { deskPad.requestPointerLock(); } catch (_) {}
  }
  updateStatus();
}

function releaseAll() {
  if (mvTimer) { clearTimeout(mvTimer); mvTimer = null; }
  if (whTimer) { clearTimeout(whTimer); whTimer = null; }
  mvX = mvY = whX = whY = 0;
  dragLast = null;
  held.clear();
  ev({t: 'ra'});
  updateStatus();
}

deskPad.addEventListener('click', () => {
  deskPad.focus();
  deskActive = true;
  updateStatus();
});
deskPad.addEventListener('dblclick', () => lockMouse());
deskPad.addEventListener('focus', () => { deskActive = true; updateStatus(); });
deskPad.addEventListener('blur', () => {
  if (!mouseLocked) {
    deskActive = false;
    releaseAll();
  }
});

document.addEventListener('pointerlockchange', () => {
  mouseLocked = (document.pointerLockElement === deskPad);
  if (!mouseLocked && document.activeElement !== deskPad) deskActive = false;
  if (!mouseLocked) releaseAll();
  else updateStatus();
});

deskPad.addEventListener('contextmenu', e => e.preventDefault());

deskPad.addEventListener('mousedown', e => {
  if (!mouseLocked && e.target.closest && e.target.closest('button')) return;
  deskPad.focus();
  deskActive = true;
  if (!mouseLocked) dragLast = {x: e.clientX, y: e.clientY};
  ev({t: 'md', b: e.button});
  held.add('M' + e.button);
  updateStatus();
});
document.addEventListener('mouseup', e => {
  if (held.has('M' + e.button)) {
    held.delete('M' + e.button);
    ev({t: 'mu', b: e.button});
    updateStatus();
  }
  dragLast = null;
});

document.addEventListener('mousemove', e => {
  if (mode !== 'desktop') return;
  let dx = 0, dy = 0;
  const s = Number(sensEl.value) || 1.2;
  if (mouseLocked) {
    dx = e.movementX * s;
    dy = e.movementY * s;
  } else if (dragLast && (e.buttons & 7)) {
    dx = (e.clientX - dragLast.x) * s;
    dy = (e.clientY - dragLast.y) * s;
    dragLast = {x: e.clientX, y: e.clientY};
  } else {
    return;
  }
  if (!dx && !dy) return;
  mvX += dx; mvY += dy;
  if (!mvTimer) mvTimer = setTimeout(flushDeskMove, 16);
});

deskPad.addEventListener('wheel', e => {
  if (!deskActive && !mouseLocked) return;
  e.preventDefault();
  const sign = natScrollEl.checked ? 1 : -1;
  const stepY = e.deltaY ? (Math.sign(e.deltaY) * sign) : 0;
  const stepX = e.deltaX ? Math.sign(e.deltaX) : 0;
  whY += stepY; whX += stepX;
  if (!whTimer) whTimer = setTimeout(flushDeskWheel, 30);
}, {passive: false});

document.addEventListener('keydown', e => {
  if (mode !== 'desktop' || (!deskActive && !mouseLocked)) return;
  if (e.target && (e.target.tagName === 'INPUT' || e.target.tagName === 'TEXTAREA')) return;
  if (e.code === 'Escape' && mouseLocked) return; // let browser unlock pointer cleanly
  e.preventDefault();
  if (e.repeat) return;
  held.add(e.code);
  ev({t: 'kd', c: e.code});
  updateStatus();
});

document.addEventListener('keyup', e => {
  if (mode !== 'desktop') return;
  if (!held.has(e.code)) return;
  e.preventDefault();
  held.delete(e.code);
  ev({t: 'ku', c: e.code});
  updateStatus();
});

// Keepalive heartbeat while any key/button is held (prevents watchdog auto-release during long holds)
setInterval(() => {
  if (held.size > 0) ev({t: 'hb'});
}, 1500);

window.addEventListener('blur', releaseAll);
document.addEventListener('visibilitychange', () => { if (document.hidden) releaseAll(); });
window.addEventListener('pagehide', () => {
  if (navigator.sendBeacon) {
    navigator.sendBeacon('/api/ev' + qs, new Blob([JSON.stringify({t: 'ra'})], {type: 'application/json'}));
  }
});
</script>
</body>
</html>
"""


def make_handler(dev: UInputDevice, token: str):
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt, *args):
            return

        def _authorized(self) -> bool:
            if not token:
                return True
            q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
            got = (q.get("t") or [""])[0]
            return hmac.compare_digest(got, token)

        def _send(self, code: int, body: bytes, ctype: str = "application/json"):
            try:
                self.send_response(code)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

        def do_GET(self):
            if not self._authorized():
                self._send(403, b'{"ok":false,"error":"forbidden"}')
                return
            self._send(200, HTML.encode("utf-8"), "text/html; charset=utf-8")

        def do_POST(self):
            if not self._authorized():
                self._send(403, b'{"ok":false,"error":"forbidden"}')
                return
            try:
                length = min(int(self.headers.get("Content-Length", "0")), 8192)
                data = json.loads(self.rfile.read(length) or b"{}")
            except (ValueError, json.JSONDecodeError):
                self._send(400, b'{"ok":false,"error":"bad_json"}')
                return

            path = urllib.parse.urlparse(self.path).path
            if path == "/api/ev":
                t = data.get("t")
                if t == "kd":
                    code = JS_CODE_MAP.get(str(data.get("c", "")))
                    if code is not None:
                        dev.key_state(code, True)
                elif t == "ku":
                    code = JS_CODE_MAP.get(str(data.get("c", "")))
                    if code is not None:
                        dev.key_state(code, False)
                elif t == "md":
                    btn = MOUSE_BTNS.get(int(data.get("b", 0)))
                    if btn is not None:
                        dev.btn_state(btn, True)
                elif t == "mu":
                    btn = MOUSE_BTNS.get(int(data.get("b", 0)))
                    if btn is not None:
                        dev.btn_state(btn, False)
                elif t == "mv":
                    dx = max(-500, min(500, int(data.get("dx", 0))))
                    dy = max(-500, min(500, int(data.get("dy", 0))))
                    dev.move(dx, dy)
                elif t == "wh":
                    dy = max(-10, min(10, int(data.get("dy", 0))))
                    dx = max(-10, min(10, int(data.get("dx", 0))))
                    dev.wheel(dy=dy, dx=dx)
                elif t == "ra":
                    dev.release_all()
                elif t == "hb":
                    dev.touch()
                else:
                    self._send(400, b'{"ok":false,"error":"unknown_ev"}')
                    return
            elif path == "/api/key":
                name = str(data.get("name", "")).upper()
                if name == "BTN_LEFT":
                    dev.tap_key(BTN_LEFT)
                elif name == "BTN_RIGHT":
                    dev.tap_key(BTN_RIGHT)
                elif name == "BTN_MIDDLE":
                    dev.tap_key(BTN_MIDDLE)
                elif name in KEYS:
                    dev.tap_key(KEYS[name])
                else:
                    self._send(400, b'{"ok":false,"error":"unknown_key"}')
                    return
            elif path == "/api/combo":
                raw = data.get("keys") or []
                codes = [KEYS[str(x).upper()] for x in raw[:6] if str(x).upper() in KEYS]
                if not codes:
                    self._send(400, b'{"ok":false,"error":"bad_combo"}')
                    return
                dev.combo(codes)
            elif path == "/api/move":
                dx = max(-500, min(500, int(data.get("dx", 0))))
                dy = max(-500, min(500, int(data.get("dy", 0))))
                dev.move(dx, dy)
            elif path == "/api/wheel":
                dy = max(-10, min(10, int(data.get("delta", 0))))
                dev.wheel(dy=dy)
            elif path == "/api/text":
                dev.type_text(str(data.get("text", "")))
            else:
                self._send(404, b'{"ok":false,"error":"not_found"}')
                return
            self._send(200, b'{"ok":true}')

    return Handler


class ReusableThreadingHTTPServer(http.server.ThreadingHTTPServer):
    allow_reuse_address = True


def main():
    ap = argparse.ArgumentParser(description="Zero-dependency uinput phone & desktop web remote")
    ap.add_argument("--bind", default="0.0.0.0")
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--token", default="", help="Optional URL query token (?t=TOKEN)")
    args = ap.parse_args()

    dev = UInputDevice()
    try:
        srv = ReusableThreadingHTTPServer((args.bind, args.port), make_handler(dev, args.token))
        print(f"jmsd200a-webremote listening on http://{args.bind}:{args.port}/")
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        dev.close()


if __name__ == "__main__":
    main()
