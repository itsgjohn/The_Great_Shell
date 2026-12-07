#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Controls check, sourced by check-controls.sh: the disabled case.
# shellcheck disable=SC2154,SC2034 # shared names come from check-controls.sh, and it uses ours

disabled_actions() {
	sleep "$start_wait_seconds"
	shell_command controls show >"$CHECK_DIR/reply.txt"
	sleep "$step_seconds"
	shoot open
}

case_disabled() {
	CASE_CONFIG='[theme]
icon_font = Material Icons'
	run_controls_case disabled '' disabled_actions "$settle_short_seconds"
	expect_file_has "$CHECK_DIR/reply.txt" "a disabled control centre replies disabled" '^disabled$'
	expect_log_lines "nothing opens" 'controls: open' 0
	expect_pixel_in "$CHECK_DIR/open.ppm" "nothing is drawn" 16 16 "$(pixel_of "$CHECK_DIR/open.ppm" 100 300)"
}

