#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Bluetooth popout check: fake BlueZ with two paired devices.
# Sourced by check-popouts.sh, which gives it the shared helpers.
# shellcheck disable=SC2154,SC2034 # shared names come from check-popouts.sh, and it uses ours

bluetooth_config='[theme]
icon_font = Material Icons
[bar]
right = bluetooth, clock'
# The bluetooth module's icon; its card is 280 wide, so like the audio card
# it spans x 994-1273 from y 42. On it: the switch, and the first
# row of the device list (row 0 spans y 142-173).
bluetooth_x=1204
bluetooth_y=18
card_x_bluetooth=1000
bt_switch_x=1230
bt_switch_y=103
first_device_x=1100
first_device_y=158
# Opens the card, connects and disconnects the first device, then switches
# the adapter off and on.
bluetooth_pointer_actions() {
	sleep "$start_wait_seconds"
	point move "$bluetooth_x" "$bluetooth_y"
	sleep "$step_seconds"
	shoot hover
	point move "$first_device_x" "$first_device_y"
	point click
	sleep "$step_seconds"
	shoot connected
	point click
	sleep "$step_seconds"
	shoot disconnected
	point move "$bt_switch_x" "$bt_switch_y"
	point click
	sleep "$step_seconds"
	shoot power_off
	point click
	sleep "$step_seconds"
}

case_bluetooth() {
	settle_seconds=$long_settle_seconds
	run_popout_case bluetooth "$bluetooth_config" bluetooth_pointer_actions no no no yes
	expect_pixel_in "$CHECK_DIR/hover.ppm" "hovering the bluetooth module opens its card" "$card_x_bluetooth" "$card_y" "$card_rgb"
	before=$(read_pixel "$CHECK_DIR/hover.ppm" "$first_device_x" "$first_device_y")
	expect_other_pixel_in "$CHECK_DIR/connected.ppm" "a connected device's row is lifted" "$first_device_x" "$first_device_y" "$before"
	expect_log_lines "a click connects the first device" 'bluetooth: Connect Device 1$' 1
	expect_file_has "$CHECK_DIR/bluez.log" "BlueZ connected the device" 'fake: device 1 connected true'
	expect_log_lines "a second click disconnects it" 'bluetooth: Disconnect Device 1$' 1
	expect_file_has "$CHECK_DIR/bluez.log" "BlueZ disconnected the device" 'fake: device 1 connected false'
	expect_log_lines "the switch turns the adapter off" 'bluetooth: set power off$' 1
	expect_file_has "$CHECK_DIR/bluez.log" "BlueZ has the adapter off" 'fake: powered false'
	expect_log_lines "the switch turns the adapter on again" 'bluetooth: set power on$' 1
	expect_file_has "$CHECK_DIR/bluez.log" "BlueZ has the adapter on" 'fake: powered true'
}
