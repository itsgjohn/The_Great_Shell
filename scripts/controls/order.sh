#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Controls check, sourced by check-controls.sh: the section order, Escape and click away case.
# shellcheck disable=SC2154,SC2034 # shared names come from check-controls.sh, and it uses ours

# The power button is the header's right end; it is only there with the
# header first. Escape and a click on the backdrop close the panel.
order_actions() {
	sleep "$start_wait_seconds"
	shell_command controls show >/dev/null
	sleep "$step_seconds"
	shoot header_first
	printf '%s\n' "$CHECK_REORDERED" >"$CHECK_CONF.new"
	mv "$CHECK_CONF.new" "$CHECK_CONF"
	sleep "$step_seconds"
	sleep "$step_seconds"
	shoot header_second
	type_keys -k Escape
	shoot escaped
	shell_command controls show >/dev/null
	sleep "$step_seconds"
	click_screen 300 400
	shoot clicked_away
}

case_order() {
	CASE_SECTIONS='header, levels' CASE_TOGGLES='wifi' CASE_CONFIG=
	CHECK_DIR=$work_dir/order-extra
	mkdir -p "$CHECK_DIR"
	CHECK_REORDERED=$(CHECK_DIR=$CHECK_DIR config_for 'levels, header' 'wifi')
	CHECK_CONF=$work_dir/order/ryoku/shell.conf
	export CHECK_REORDERED CHECK_CONF
	run_controls_case order '' order_actions "$settle_long_seconds" audio
	# The power button's middle, at the header's right end.
	power_x=$((380 - 16 - 20))
	power_y=$((16 + 28))
	expect_other_pixel_in "$CHECK_DIR/header_first.ppm" "the header first draws its power button" "$power_x" "$power_y" "$card_rgb"
	expect_pixel_in "$CHECK_DIR/header_second.ppm" "after the reload the order is changed" "$power_x" "$power_y" "$card_rgb"
	expect_log_lines "the panel opens twice" 'controls: open$' 2
	expect_log_lines "Escape and a click away close it" 'controls: closed$' 2
}

