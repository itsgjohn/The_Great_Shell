#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Controls check, sourced by check-controls.sh: the notifications case.
# shellcheck disable=SC2154,SC2034 # shared names come from check-controls.sh, and it uses ours

# Three notifications are in the history; the first row drops one, then
# Clear all empties the list.
notifications_actions() {
	sleep "$start_wait_seconds"
	notify -a mail "First" "one"
	notify -a mail "Second" "two"
	notify -a chat "Third" "three"
	sleep "$step_seconds"
	shell_command notifications list >"$CHECK_DIR/list-before.txt"
	shell_command controls show >/dev/null
	sleep "$step_seconds"
	shoot open
	click 100 60
	shell_command notifications list >"$CHECK_DIR/list-picked.txt"
	shoot picked
	click 320 30
	shell_command notifications list >"$CHECK_DIR/list-cleared.txt"
	shoot cleared
	shell_command controls hide >/dev/null
	sleep "$step_seconds"
}

case_notifications() {
	CASE_SECTIONS=notifications CASE_TOGGLES='wifi' CASE_CONFIG=
	run_controls_case notifications '' notifications_actions "$settle_long_seconds"
	expect_log_lines "the panel opens" 'controls: open$' 1
	expect_line_count "$CHECK_DIR/list-before.txt" "three notifications are held" 3
	expect_other_pixel_in "$CHECK_DIR/open.ppm" "history rows are drawn" 200 60 "$card_rgb"
	expect_line_count "$CHECK_DIR/list-picked.txt" "a click on a row drops its entry" 2
	expect_line_count "$CHECK_DIR/list-cleared.txt" "Clear all empties the history" 0
	expect_pixel_in "$CHECK_DIR/cleared.ppm" "no rows are drawn after Clear all" 200 60 "$card_rgb"
}

