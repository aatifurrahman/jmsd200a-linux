#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Zero-dependency phone web remote for JMSD200A Linux (Wayland, Xorg & Kodi).

Serves a lightweight mobile-first touchpad, D-pad, media controller, and text
input bar over HTTP and injects real Linux input events via /dev/uinput.
Requires only Python 3 stdlib (no KDE Connect, Qt, GTK, or pip packages).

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
REL_WHEEL = 0x08
BUS_VIRTUAL = 0x06

UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_SET_RELBIT = 0x40045566
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502

BTN_LEFT = 0x110
BTN_RIGHT = 0x111

KEYS = {
    "ESC": 1, "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11,
    "MINUS": 12, "EQUAL": 13, "BACKSPACE": 14, "TAB": 15,
    "Q": 16, "W": 17, "E": 18, "R": 19, "T": 20, "Y": 21, "U": 22, "I": 23, "O": 24, "P": 25,
    "LBRACE": 26, "RBRACE": 27, "ENTER": 28, "LCTRL": 29,
    "A": 30, "S": 31, "D": 32, "F": 33, "G": 34, "H": 35, "J": 36, "K": 37, "L": 38,
    "SEMICOLON": 39, "APOSTROPHE": 40, "GRAVE": 41, "LSHIFT": 42, "BACKSLASH": 43,
    "Z": 44, "X": 45, "C": 46, "V": 47, "B": 48, "N": 49, "M": 50,
    "COMMA": 51, "DOT": 52, "SLASH": 53, "SPACE": 57,
    "UP": 103, "LEFT": 105, "RIGHT": 106, "DOWN": 108,
    "MUTE": 113, "VOLDOWN": 114, "VOLUP": 115, "POWER": 116,
    "MENU": 127, "HOME": 172, "BACK": 158,
    "NEXT": 163, "PLAYPAUSE": 164, "PREV": 165, "STOP": 166,
    "REWIND": 168, "FASTFWD": 208,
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
for ch in "abcdefghijklmnopqrstuvwxyz":
    ASCII_MAP[ch] = (ch.upper(), False)
    ASCII_MAP[ch.upper()] = (ch.upper(), True)
for ch in "0123456789":
    ASCII_MAP[ch] = (ch, False)

# Legacy struct uinput_user_dev (fixed 1116 bytes on LP64 & ILP32 Linux)
UINPUT_USER_DEV_FMT = "80sHHHHi" + ("i" * 64) * 4


class UInputDevice:
    def __init__(self, name: str = "jmsd200a-webremote"):
        self.lock = threading.Lock()
        self.fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
        fcntl.ioctl(self.fd, UI_SET_EVBIT, EV_KEY)
        fcntl.ioctl(self.fd, UI_SET_EVBIT, EV_REL)
        for code in KEYS.values():
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, code)
        for btn in (BTN_LEFT, BTN_RIGHT):
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, btn)
        for rel in (REL_X, REL_Y, REL_WHEEL):
            fcntl.ioctl(self.fd, UI_SET_RELBIT, rel)
        dev = struct.pack(
            UINPUT_USER_DEV_FMT,
            name.encode("utf-8")[:79],
            BUS_VIRTUAL,
            0x1D5A,
            0x9001,
            1,
            0,
            *([0] * 256),
        )
        os.write(self.fd, dev)
        fcntl.ioctl(self.fd, UI_DEV_CREATE)
        time.sleep(0.15)

    def _emit(self, ev_type: int, code: int, value: int) -> None:
        os.write(self.fd, struct.pack("llHHi", 0, 0, ev_type, code, value))

    def _syn(self) -> None:
        self._emit(EV_SYN, SYN_REPORT, 0)

    def tap_key(self, code: int, shift: bool = False) -> None:
        with self.lock:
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

    def move(self, dx: int, dy: int) -> None:
        with self.lock:
            if dx:
                self._emit(EV_REL, REL_X, int(dx))
            if dy:
                self._emit(EV_REL, REL_Y, int(dy))
            self._syn()

    def wheel(self, delta: int) -> None:
        with self.lock:
            self._emit(EV_REL, REL_WHEEL, int(delta))
            self._syn()

    def type_text(self, text: str) -> int:
        sent = 0
        for ch in text[:256]:
            mapping = ASCII_MAP.get(ch)
            if not mapping:
                continue
            name, shift = mapping
            self.tap_key(KEYS[name], shift=shift)
            sent += 1
        return sent

    def close(self) -> None:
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
  :root { color-scheme: dark; }
  body { margin:0; font-family: system-ui,sans-serif; background:#0d1117; color:#e6edf3; touch-action:manipulation; }
  .wrap { max-width:440px; margin:0 auto; padding:12px; display:flex; flex-direction:column; gap:10px; }
  h1 { font-size:15px; margin:0; color:#8b949e; text-align:center; font-weight:600; }
  .row { display:flex; gap:8px; }
  button { flex:1; padding:14px 8px; border:1px solid #30363d; border-radius:12px; background:#161b22; color:#f0f6fc; font-size:15px; font-weight:600; }
  button:active { background:#1f6feb; border-color:#58a6ff; }
  .ok { background:#1f6feb; border-color:#388bfd; }
  .pad { height:180px; background:#161b22; border:1px dashed #30363d; border-radius:14px; display:flex; align-items:center; justify-content:center; color:#6e7681; touch-action:none; user-select:none; }
  form { display:flex; gap:8px; }
  input { flex:1; padding:12px; border-radius:10px; border:1px solid #30363d; background:#0d1117; color:#f0f6fc; font-size:15px; }
</style>
</head>
<body>
<div class="wrap">
  <h1>JMSD200A Linux Remote</h1>
  <div class="row">
    <button onclick="k('BACK')">Back</button>
    <button onclick="k('HOME')">Home</button>
    <button onclick="k('MENU')">Menu</button>
  </div>
  <div class="row"><button onclick="k('UP')">&#9650;</button></div>
  <div class="row">
    <button onclick="k('LEFT')">&#9664;</button>
    <button class="ok" onclick="k('ENTER')">OK</button>
    <button onclick="k('RIGHT')">&#9654;</button>
  </div>
  <div class="row"><button onclick="k('DOWN')">&#9660;</button></div>
  <div class="row">
    <button onclick="k('REWIND')">-10s</button>
    <button onclick="k('PLAYPAUSE')">Play/Pause</button>
    <button onclick="k('FASTFWD')">+10s</button>
  </div>
  <div class="row">
    <button onclick="k('VOLDOWN')">Vol -</button>
    <button onclick="k('MUTE')">Mute</button>
    <button onclick="k('VOLUP')">Vol +</button>
  </div>
  <div id="pad" class="pad">Touchpad (drag move, tap click)</div>
  <div class="row">
    <button onclick="k('BTN_LEFT')">Left Click</button>
    <button onclick="k('BTN_RIGHT')">Right Click</button>
    <button onclick="w(1)">Scr &#9650;</button>
    <button onclick="w(-1)">Scr &#9660;</button>
  </div>
  <form onsubmit="return sendText()">
    <input id="txt" placeholder="Type text to send to STB..." autocomplete="off">
    <button type="submit" style="flex:0 0 80px">Send</button>
  </form>
  <div class="row">
    <button onclick="k('BACKSPACE')">Bksp</button>
    <button onclick="k('TAB')">Tab</button>
    <button onclick="k('ESC')">Esc</button>
    <button onclick="k('ENTER')">Enter</button>
  </div>
</div>
<script>
const tok = new URLSearchParams(location.search).get('t') || '';
const post = (p, b) => fetch(p + (tok ? '?t=' + encodeURIComponent(tok) : ''), {
  method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify(b)
});
const k = name => post('/api/key', {name});
const w = d => post('/api/wheel', {delta:d});
function sendText() {
  const el = document.getElementById('txt');
  if (el.value) { post('/api/text', {text:el.value}); el.value = ''; }
  return false;
}
let lx = null, ly = null, moved = false, pendingX = 0, pendingY = 0, timer = null;
const flush = () => {
  timer = null;
  if (pendingX || pendingY) {
    post('/api/move', {dx:Math.round(pendingX), dy:Math.round(pendingY)});
    pendingX = 0; pendingY = 0;
  }
};
const pad = document.getElementById('pad');
pad.addEventListener('touchstart', e => {
  const t = e.touches[0]; lx = t.clientX; ly = t.clientY; moved = false;
}, {passive:true});
pad.addEventListener('touchmove', e => {
  e.preventDefault();
  const t = e.touches[0];
  const dx = (t.clientX - lx) * 1.6, dy = (t.clientY - ly) * 1.6;
  lx = t.clientX; ly = t.clientY;
  if (Math.abs(dx) + Math.abs(dy) > 1.5) moved = true;
  pendingX += dx; pendingY += dy;
  if (!timer) timer = setTimeout(flush, 25);
}, {passive:false});
pad.addEventListener('touchend', () => {
  if (!moved) k('BTN_LEFT');
  lx = null; ly = null;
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
            self.send_response(code)
            self.send_header("Content-Type", ctype)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            if not self._authorized():
                self._send(403, b'{"ok":false,"error":"forbidden"}')
                return
            self._send(200, HTML.encode("utf-8"), "text/html; charset=utf-8")

        def do_POST(self):
            if not self._authorized():
                self._send(403, b'{"ok":false,"error":"forbidden"}')
                return
            length = min(int(self.headers.get("Content-Length", "0")), 4096)
            data = json.loads(self.rfile.read(length) or b"{}")
            path = urllib.parse.urlparse(self.path).path
            if path == "/api/key":
                name = str(data.get("name", "")).upper()
                if name == "BTN_LEFT":
                    dev.tap_key(BTN_LEFT)
                elif name == "BTN_RIGHT":
                    dev.tap_key(BTN_RIGHT)
                elif name in KEYS:
                    dev.tap_key(KEYS[name])
                else:
                    self._send(400, b'{"ok":false,"error":"unknown_key"}')
                    return
            elif path == "/api/move":
                dx = max(-200, min(200, int(data.get("dx", 0))))
                dy = max(-200, min(200, int(data.get("dy", 0))))
                dev.move(dx, dy)
            elif path == "/api/wheel":
                delta = max(-5, min(5, int(data.get("delta", 0))))
                dev.wheel(delta)
            elif path == "/api/text":
                dev.type_text(str(data.get("text", "")))
            else:
                self._send(404, b'{"ok":false,"error":"not_found"}')
                return
            self._send(200, b'{"ok":true}')

    return Handler


def main():
    ap = argparse.ArgumentParser(description="Zero-dependency uinput phone web remote")
    ap.add_argument("--bind", default="0.0.0.0")
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--token", default="", help="Optional URL query token (?t=TOKEN)")
    args = ap.parse_args()

    dev = UInputDevice()
    try:
        srv = http.server.ThreadingHTTPServer((args.bind, args.port), make_handler(dev, args.token))
        print(f"jmsd200a-webremote listening on http://{args.bind}:{args.port}/")
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        dev.close()


if __name__ == "__main__":
    main()
