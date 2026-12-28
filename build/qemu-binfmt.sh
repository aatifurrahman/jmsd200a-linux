#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# Ensure arm64 binaries run via qemu-user (supports both Ubuntu 26.04's
# /usr/bin/qemu-aarch64 and Debian/Fedora's /usr/bin/qemu-aarch64-static).
set -euo pipefail
# No QEMU emulation needed on native arm64 hosts (e.g. ubuntu-24.04-arm CI).
[ "$(uname -m)" = "aarch64" ] && exit 0
BM=/proc/sys/fs/binfmt_misc
[ -f "$BM/register" ] || mount -t binfmt_misc binfmt_misc "$BM"
if ! grep -q '^flags:.*F' "$BM/qemu-aarch64" 2>/dev/null; then
	QBIN="$(command -v qemu-aarch64-static || command -v qemu-aarch64 || true)"
	[ -n "$QBIN" ] || { echo "install qemu-user qemu-user-binfmt (Ubuntu 26.04) or qemu-user-static" >&2; exit 1; }
	[ -f "$BM/qemu-aarch64" ] && echo -1 > "$BM/qemu-aarch64"
	printf '%s' ":qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:$QBIN:F" > "$BM/register"
fi
grep -q '^magic 7f454c460201010000000000000000000200b700' "$BM/qemu-aarch64" ||
	{ echo "unexpected qemu-aarch64 binfmt entry" >&2; exit 1; }
