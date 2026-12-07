#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Retheme check: with `retheme` on, the colours file is written and the bar
# pill repaints in the new surface colour.
# Sourced by check-wallpaper.sh, which gives it the shared helpers.
# shellcheck disable=SC2154,SC2034 # shared names come from check-wallpaper.sh, and it uses ours

default_pill_rgb='38 36 45'
# The pill probe of check-theme.sh: inside the bar's left pill.
pill_probe_x=10
pill_probe_y=18

action_retheme() {
	start_daemon ''
	shoot before
	ws set "$IMAGES/orange.png" >/dev/null
	sleep "$start_wait_seconds"
	sleep "$start_wait_seconds"
	shoot after
}

case_retheme() {
	case_settle_seconds=$((3 * start_wait_seconds + 6))
	colors_file=$work_dir/retheme/colors.json
	run_case retheme retheme '[wallpaper]' 'enabled = true' 'retheme = true' '[theme]' 'source = matugen' "colors_file = $colors_file"
	expect_at "before the retheme the pill has the default colour" "$CHECK_DIR/before.ppm" "$pill_probe_x" "$pill_probe_y" "$default_pill_rgb"
	expect_log_lines "retheme finishes" 'wallpaper: retheme done' 1
	if [ -s "$colors_file" ]; then
		report ok "retheme wrote the colours file"
	else
		report bad "retheme wrote the colours file" "$colors_file is missing or empty"
		return
	fi
	hex=$(sed -n 's/.*"surfaceContainer": "#\([0-9a-f]*\)".*/\1/p' "$colors_file")
	want="$((0x$(printf '%s' "$hex" | cut -c1-2))) $((0x$(printf '%s' "$hex" | cut -c3-4))) $((0x$(printf '%s' "$hex" | cut -c5-6)))"
	if [ "$want" = "$default_pill_rgb" ]; then
		report bad "the new surfaceContainer differs from the default" "both are $want"
	fi
	expect_at "the bar pill repaints in the new colour ($want)" "$CHECK_DIR/after.ppm" "$pill_probe_x" "$pill_probe_y" "$want"
}

