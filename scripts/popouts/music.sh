#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Music popout check: fake MPRIS player on a private session bus.
# Sourced by check-popouts.sh, which gives it the shared helpers.
# shellcheck disable=SC2154,SC2034 # shared names come from check-popouts.sh, and it uses ours

music_config='[theme]
icon_font = Material Icons
[bar]
right = music, clock'
# The music module ("First Song - Test Band" after a note icon, x 1052-1215);
# its card is 300 wide and clamped to the right edge, so it spans x 974-1273
# from y 42. On it: the play-pause button in the middle of the button row
# (y 170-209), the next button, and the cover's left half (the cover spans
# x 990-1061, y 98-169), which the test cover paints red.
music_x=1100
music_y=18
card_x_music=980
play_x=1124
play_y=190
next_x=1180
cover_x=1000
cover_y=130
cover_rgb='255 0 0'
# Usage: write_test_cover file
# Writes a 2x1 PNG: one opaque red pixel, one half see-through green one
# (the same picture as `test_png` in src/image/png.zig).
write_test_cover() {
	{
		printf '\211\120\116\107\015\012\032\012\000\000\000\015\111\110\104\122'
		printf '\000\000\000\002\000\000\000\001\010\006\000\000\000\364\042\177'
		printf '\212\000\000\000\021\111\104\101\124\170\234\143\370\317\300\360'
		printf '\237\341\077\103\003\000\020\171\003\176\041\300\375\215\000\000'
		printf '\000\000\111\105\116\104\256\102\140\202'
	} >"$1"
}

# Opens the card, presses play-pause, then has the player change track
# (with a cover) and presses next.
music_pointer_actions() {
	sleep "$start_wait_seconds"
	shoot start
	point move "$music_x" "$music_y"
	sleep "$step_seconds"
	shoot hover
	point move "$play_x" "$play_y"
	point click
	sleep "$step_seconds"
	shoot paused
	echo "track Second Song|Other Band|file://$CHECK_DIR/cover.png" >"$CHECK_DIR/music.in"
	sleep "$step_seconds"
	shoot track
	point move "$next_x" "$play_y"
	point click
	sleep "$step_seconds"
}

case_music() {
	settle_seconds=$long_settle_seconds
	run_popout_case music "$music_config" music_pointer_actions no no no no yes
	expect_log_lines "the module follows the playing player" 'music: playing First Song - Test Band$' 1
	expect_log_lines "no empty track shows before the player answers" 'music: stopped' 0
	expect_other_pixel_in "$CHECK_DIR/start.ppm" "the module takes room in the right pill" "$music_x" "$music_y" "$(read_pixel "$CHECK_DIR/start.ppm" "$away_x" "$music_y")"
	expect_pixel_in "$CHECK_DIR/hover.ppm" "hovering the music module opens its card" "$card_x_music" "$card_y" "$card_rgb"
	expect_log_lines "the play-pause button is sent" 'music: play_pause$' 1
	expect_file_has "$CHECK_DIR/music.log" "the player got PlayPause" 'fake: PlayPause'
	expect_log_lines "the module follows the pause" 'music: paused First Song - Test Band$' 1
	expect_log_lines "a track change is followed" 'music: paused Second Song - Other Band$' 1
	expect_pixel_in "$CHECK_DIR/track.ppm" "the card shows the PNG cover" "$cover_x" "$cover_y" "$cover_rgb"
	expect_other_pixel_in "$CHECK_DIR/paused.ppm" "no cover before the player names one" "$cover_x" "$cover_y" "$cover_rgb"
	expect_file_has "$CHECK_DIR/music.log" "the next button reaches the player" 'fake: Next'
}
