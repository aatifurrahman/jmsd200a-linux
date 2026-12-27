#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-only
# Front LED controller adapted for Jio JMSD200A (jmsd:green:power / jmsd:red:power).
# Normal Option B USB boot: solid green (red keeps rc-feedback trigger).
# Clean halt/poweroff/reboot: solid red. Rescue (jroot=cache): red slow blink.
PATH=/usr/sbin:/usr/bin:/sbin:/bin
G=/sys/class/leds/jmsd:green:power
R=/sys/class/leds/jmsd:red:power
ST=/run/jmsd200a-led.state

w() { { printf '%s\n' "$2" > "$1"; } 2>/dev/null; }
led() {
	[ -d "$1" ] || return 0
	case $2 in
	off)       w "$1/trigger" none; w "$1/brightness" 0 ;;
	on)        w "$1/trigger" none; w "$1/brightness" "$(cat "$1/max_brightness" 2>/dev/null || echo 1)" ;;
	heartbeat) w "$1/trigger" heartbeat || led "$1" timer 100 900 ;;
	timer)     if w "$1/trigger" timer; then w "$1/delay_on" "$3"; w "$1/delay_off" "$4"; else led "$1" on; fi ;;
	rc)        w "$1/brightness" 0; w "$1/trigger" rc-feedback || true ;;
	esac
	return 0
}
normal() {
	case " $(cat /proc/cmdline 2>/dev/null) " in
	*" jroot=cache "*) echo rescue ;;
	*) echo ok ;;
	esac
}
current() { s=$(cat "$ST" 2>/dev/null); echo "${s:-$(normal)}"; }
show() {
	case $1 in
	booting) led "$R" rc; led "$G" heartbeat ;;
	ok)      led "$R" rc; led "$G" on ;;
	update)  led "$R" off; led "$G" timer 100 100 ;;
	rescue)  led "$G" off; led "$R" timer 500 500 ;;
	halt)    led "$G" off; led "$R" on ;;
	esac
}

case ${1:-} in
booting|ok|update|rescue) w "$ST" "$1"; show "$1" ;;
halt|poweroff|reboot|kexec) w "$ST" halt; show halt ;;
default) rm -f "$ST" 2>/dev/null; show "$(normal)" ;;
apply) show "$(current)" ;;
ack) led "$R" off; led "$G" off; sleep 0.15; led "$G" on; sleep 0.2; led "$G" off; sleep 0.15; show "$(current)" ;;
hold) led "$G" off; led "$R" timer 100 100 ;;
*) echo "usage: jmsd200a-led booting|ok|update|rescue|halt|default|apply|ack|hold" >&2; exit 2 ;;
esac
exit 0
