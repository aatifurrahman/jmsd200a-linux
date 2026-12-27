#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Toggle optional 2.1 GHz CPU boost on JMSD200A (default is 2.0 GHz / 2004 MHz).
set -euo pipefail
CONF=/etc/tmpfiles.d/jmsc200a-boost.conf
case "${1:-status}" in
on)
    [ "$(id -u)" = 0 ] || { echo "Run with sudo" >&2; exit 1; }
    echo 'w- /sys/devices/system/cpu/cpufreq/boost - - - - 1' > "$CONF"
    systemd-tmpfiles --create "$CONF"
    echo "boost=$(cat /sys/devices/system/cpu/cpufreq/boost) max_freq=$(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq)"
    ;;
off)
    [ "$(id -u)" = 0 ] || { echo "Run with sudo" >&2; exit 1; }
    rm -f "$CONF"
    echo "Removed $CONF — reboot required to drop 2.1 GHz cap back to 2004000 kHz."
    ;;
status)
    echo "conf=$([ -f "$CONF" ] && echo enabled || echo disabled)"
    [ -r /sys/devices/system/cpu/cpufreq/boost ] && echo "boost=$(cat /sys/devices/system/cpu/cpufreq/boost)"
    [ -r /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq ] && echo "scaling_max_freq=$(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq)"
    ;;
*) echo "Usage: $0 on|off|status" >&2; exit 2 ;;
esac
