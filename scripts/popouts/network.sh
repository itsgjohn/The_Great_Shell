#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Network popout check: fake NetworkManager with wifi.
# Sourced by check-popouts.sh, which gives it the shared helpers.
# shellcheck disable=SC2154,SC2034 # shared names come from check-popouts.sh, and it uses ours

network_config='[theme]
icon_font = Material Icons
[bar]
right = network, clock'
# The network module's icon; the card is 300 wide, so it spans x 974-1273
# from y 42. On it: the switch, the second and the third row of the list
# (the first is the connected network), and a point in the third row's
# left padding to see it appear.
network_x=1204
network_y=18
card_x_network=980
card_y_network=300
wifi_switch_x=1230
wifi_switch_y=103
second_row_x=1100
second_row_y=194
third_row_x=1100
third_row_y=230
third_row_pixel_x=990
# Opens the card, adds the third access point, clicks the saved second one
# and the unsaved third one, then switches the radio off and on.
network_pointer_actions() {
	sleep "$start_wait_seconds"
	point move "$network_x" "$network_y"
	sleep "$step_seconds"
	shoot hover
	echo ap_add >"$CHECK_DIR/network.in"
	sleep "$step_seconds"
	shoot added
	point move "$second_row_x" "$second_row_y"
	point click
	sleep "$step_seconds"
	point move "$third_row_x" "$third_row_y"
	point click
	sleep "$step_seconds"
	point move "$wifi_switch_x" "$wifi_switch_y"
	point click
	sleep "$step_seconds"
	shoot radio_off
	point click
	sleep "$step_seconds"
}

case_network() {
	settle_seconds=$long_settle_seconds
	run_popout_case network "$network_config" network_pointer_actions no no yes
	expect_pixel_in "$CHECK_DIR/hover.ppm" "hovering the network module opens its card" "$card_x_network" "$card_y_network" "$card_rgb"
	expect_log_lines "the card starts with the two access points" 'network: wifi on, 2 access points$' 1
	before=$(read_pixel "$CHECK_DIR/hover.ppm" "$third_row_pixel_x" "$third_row_y")
	expect_other_pixel_in "$CHECK_DIR/added.ppm" "the third row appears in the list" "$third_row_pixel_x" "$third_row_y" "$before"
	expect_log_lines "a saved network is activated" 'network: activate Cafe Open$' 1
	expect_file_has "$CHECK_DIR/network.log" "NetworkManager got the saved connection and its access point" 'fake: activate /org/freedesktop/NetworkManager/Settings/2 .* with /org/freedesktop/NetworkManager/AccessPoint/2'
	expect_log_lines "an unsaved network is not activated" 'network: Neighbour has no saved connection$' 1
	expect_log_lines "the switch turns the radio off" 'network: set wifi off$' 1
	expect_file_has "$CHECK_DIR/network.log" "NetworkManager has the radio off" 'fake: wireless enabled false'
	expect_log_lines "the card follows the radio off" 'network: wifi off, 0 access points$' 1
	expect_log_lines "the switch turns the radio on again" 'network: set wifi on$' 1
	expect_log_lines "a new access point is followed, and listed again after radio on" 'network: wifi on, 3 access points$' 2
}
