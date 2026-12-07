#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Controls check, sourced by check-controls.sh: the quick toggles case.
# shellcheck disable=SC2154,SC2034 # shared names come from check-controls.sh, and it uses ours

# Tiles: Wi-Fi top left, Bluetooth top right, Do not disturb and Caffeine
# below them. Each is clicked, so every backend is switched off or on.
toggles_actions() {
	sleep "$start_wait_seconds"
	shell_command controls show >"$CHECK_DIR/show-reply.txt"
	sleep "$step_seconds"
	shoot before
	click 100 66
	click 280 66
	click 100 118
	click 280 118
	shoot after
	shell_command controls hide >/dev/null
	sleep "$step_seconds"
}

case_toggles() {
	CASE_SECTIONS=toggles CASE_TOGGLES='wifi, bluetooth, dnd, idle_inhibit' CASE_CONFIG=
	run_controls_case toggles '' toggles_actions "$settle_long_seconds" network bluez
	expect_log_lines "the panel opens" 'controls: open$' 1
	expect_log_lines "Wi-Fi toggles off" 'controls: toggle wifi off$' 1
	expect_file_has "$CHECK_DIR/network.log" "NetworkManager has the radio off" 'fake: wireless enabled false'
	expect_log_lines "Bluetooth toggles off" 'controls: toggle bluetooth off$' 1
	expect_file_has "$CHECK_DIR/bluez.log" "BlueZ has the adapter off" 'fake: powered false'
	expect_log_lines "Do not disturb toggles on" 'controls: toggle dnd on$' 1
	expect_log_lines "the notification server is told" 'notifications: dnd on$' 1
	expect_log_lines "idle inhibit toggles on" 'controls: toggle idle_inhibit on$' 1
	expect_log_lines "the compositor was asked to inhibit idle" 'create_inhibitor' 1
	expect_other_pixel_in "$CHECK_DIR/after.ppm" "a tile that switched changes colour" 100 66 "$(pixel_of "$CHECK_DIR/before.ppm" 100 66)"
	expect_log_lines "a panel with only toggles opens no PipeWire" 'audio:' 0
}

