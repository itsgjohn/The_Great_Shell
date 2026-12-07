#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Controls check, sourced by check-controls.sh: the Wi-Fi and Bluetooth rows case.
# shellcheck disable=SC2154,SC2034 # shared names come from check-controls.sh, and it uses ours

# Wi-Fi row at the top, Bluetooth row under it. Opened, the Wi-Fi list has
# three rows (the first is the connected network); then the Bluetooth row
# is below them.
connections_actions() {
	sleep "$start_wait_seconds"
	shell_command controls show >/dev/null
	sleep "$step_seconds"
	shoot shut
	click 100 60
	shoot wifi_open
	click 100 134
	click 100 60
	click 100 96
	shoot bluetooth_open
	click 100 134
	click 100 134
	shell_command controls hide >/dev/null
	sleep "$step_seconds"
}

case_connections() {
	CASE_SECTIONS=connections CASE_TOGGLES='wifi' CASE_CONFIG=
	run_controls_case connections '' connections_actions "$settle_long_seconds" network bluez
	expect_log_lines "the panel opens" 'controls: open$' 1
	expect_other_pixel_in "$CHECK_DIR/wifi_open.ppm" "the Wi-Fi list folds open" 100 134 "$(pixel_of "$CHECK_DIR/shut.ppm" 100 134)"
	expect_log_lines "a saved network is activated" 'network: activate Cafe Open$' 1
	expect_file_has "$CHECK_DIR/network.log" "NetworkManager got the saved connection" 'fake: activate /org/freedesktop/NetworkManager/Settings/2'
	expect_log_lines "a click connects the first Bluetooth device" 'bluetooth: Connect Device 1$' 1
	expect_file_has "$CHECK_DIR/bluez.log" "BlueZ connected the device" 'fake: device 1 connected true'
	expect_log_lines "a second click disconnects it" 'bluetooth: Disconnect Device 1$' 1
}

