#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Controls check, sourced by check-controls.sh: the media section case.
# shellcheck disable=SC2154,SC2034 # shared names come from check-controls.sh, and it uses ours

media_actions() {
	sleep "$start_wait_seconds"
	shell_command controls show >/dev/null
	sleep "$step_seconds"
	shoot open
	click 296 64
	shell_command controls hide >/dev/null
	sleep "$step_seconds"
}

nomedia_actions() {
	sleep "$start_wait_seconds"
	shell_command controls show >/dev/null
	sleep "$step_seconds"
	shoot open
	shell_command controls hide >/dev/null
	sleep "$step_seconds"
}

case_media() {
	CASE_SECTIONS=media CASE_TOGGLES='wifi' CASE_CONFIG=
	run_controls_case media '' media_actions "$settle_short_seconds" mpris
	expect_log_lines "the panel opens" 'controls: open$' 1
	expect_other_pixel_in "$CHECK_DIR/open.ppm" "the media section draws its play button" 296 64 "$card_rgb"
	expect_log_lines "play-pause is sent" 'music: play_pause$' 1
	expect_file_has "$CHECK_DIR/music.log" "the player got PlayPause" 'fake: PlayPause'
	run_controls_case nomedia '' nomedia_actions "$settle_short_seconds"
	expect_pixel_in "$CHECK_DIR/open.ppm" "with no player the section is left out" 296 64 "$card_rgb"
}

