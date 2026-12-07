#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Controls check, sourced by check-controls.sh: the volume and brightness case.
# shellcheck disable=SC2154,SC2034 # shared names come from check-controls.sh, and it uses ours

# Volume row: mute button at the left, slider across the middle (50 % at
# x 182); brightness row below it (60 % at x 207).
levels_actions() {
	sleep "$start_wait_seconds"
	shell_command controls show >/dev/null
	sleep "$step_seconds"
	shoot open
	click 182 60
	timeout "$wpctl_limit_seconds" wpctl get-volume @DEFAULT_AUDIO_SINK@ >"$CHECK_DIR/volume-set.txt" 2>&1
	click 32 60
	timeout "$wpctl_limit_seconds" wpctl get-volume @DEFAULT_AUDIO_SINK@ >"$CHECK_DIR/volume-muted.txt" 2>&1
	click 205 98
	shoot brightness
	type_keys -k Tab -k Tab -k Right
	type_keys -k Tab -k Right
	shell_command controls hide >/dev/null
	sleep "$step_seconds"
}

case_levels() {
	CASE_SECTIONS=levels CASE_TOGGLES='wifi' CASE_CONFIG=
	run_controls_case levels '' levels_actions "$settle_long_seconds" audio
	expect_log_lines "the panel opens" 'controls: open$' 1
	expect_log_lines "a slider click sets the volume" 'controls: set volume 50$' 1
	expect_file_has "$CHECK_DIR/volume-set.txt" "PipeWire has the volume" 'Volume: 0.50'
	expect_file_has "$CHECK_DIR/volume-muted.txt" "the mute button mutes" 'MUTED'
	expect_log_lines "a brightness click is logged" 'controls: set brightness 60$' 1
	expect_log_lines "an arrow key steps the volume slider" 'controls: set volume 55$' 1
	expect_log_lines "an arrow key steps the brightness slider" 'controls: set brightness 65$' 1
	expect_file_has "$CHECK_DIR/backlight/$backlight_name/brightness" "logind wrote the brightness" "^$raw_for_65\$"
	expect_log_lines "levels alone open no system bus" 'system bus: open' 0
	expect_log_lines "levels alone start no wifi reader" 'network:' 0
}

