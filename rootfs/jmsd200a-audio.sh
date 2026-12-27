#!/bin/sh
# Connect the JMSD200A/JMSC200A audio path to HDMI:
# memory reader FRDDR_A -> TDM output B -> HDMI transmitter.
# Called by udev (91-jmsd200a-audio.rules) after 90-alsa-restore.rules.
# SPDX-License-Identifier: GPL-2.0-only
card=${1:-JMSD200A}
rc=0
set_ctl() {
	amixer -q -c "$card" sset "$1" "$2" 2>/dev/null || {
		logger -t jmsd200a-audio "could not set '$1' to '$2' on card $card"
		rc=1
	}
}
set_ctl 'FRDDR_A SINK 1 SEL' 'OUT 1'
set_ctl 'FRDDR_A SRC 1 EN' 'on'
set_ctl 'TDMOUT_B SRC SEL' 'IN 0'
set_ctl 'TOHDMITX I2S SRC' 'I2S B'
set_ctl 'TOHDMITX' 'on'
exit $rc
