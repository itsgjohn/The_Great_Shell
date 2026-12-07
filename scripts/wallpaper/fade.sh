#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Fade check: a new picture crossfades when animation is on, and the fade is
# logged once.
# Sourced by check-wallpaper.sh, which gives it the shared helpers.
# shellcheck disable=SC2154,SC2034 # shared names come from check-wallpaper.sh, and it uses ours

# The fade lasts duration_scale * 400 ms; this makes it long enough to catch.
fade_scale=4
fade_wait_seconds=4
fade_peek_seconds=0.3

action_fade() {
	start_daemon ''
	ws set "$IMAGES/green.png" >/dev/null
	sleep "$fade_wait_seconds"
	shoot start
	ws set "$IMAGES/t.png" >/dev/null
	# The easing is front-loaded, so look early (GNU sleep takes fractions).
	sleep "$fade_peek_seconds"
	shoot middle
	sleep "$fade_wait_seconds"
	shoot end
}

case_fade() {
	case_settle_seconds=$((start_wait_seconds + 2 * fade_wait_seconds + 8))
	run_case fade fade '[wallpaper]' 'enabled = true' 'fill = stretch' '[animation]' 'enabled = true' "duration_scale = $fade_scale"
	expect_at "the fade ends on the new picture" "$CHECK_DIR/end.ppm" "$left_x" "$probe_y" "$red_rgb"
	expect_at "the fade started from the old picture" "$CHECK_DIR/start.ppm" "$left_x" "$probe_y" "$green_rgb"
	middle=$(read_pixel "$CHECK_DIR/middle.ppm" "$left_x" "$probe_y")
	if [ "$middle" != "$green_rgb" ] && [ "$middle" != "$red_rgb" ]; then
		report ok "a screenshot mid-fade shows a mix ($middle)"
	else
		report bad "a screenshot mid-fade shows a mix" "got $middle"
	fi
	expect_log_lines "the fade is logged once" 'anim: start wallpaper fade' 2
}

