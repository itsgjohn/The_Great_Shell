#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the shell config: defaults, live reload, broken file, bar
# position, palette roles.
set -eu

default_rgb='23 22 29'
blue_rgb='48 96 160'
good_surface='#17161d'
new_surface='#3060a0'
# A pixel this far from the bar edge is clear of the pills.
edge_margin=3
probe_x=2
screen_height=720
# Inside the round left end of the left (tags) pill, in the bar's middle row.
pill_probe_x=10
pill_probe_y=18
green_rgb='16 128 64'
green_container='#108040'

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

case_default() {
	run_case default '' ''
	expect_pixel "no config gives the default bar" "$probe_x" "$edge_margin" "$default_rgb"
}

case_live_reload() {
	run_case live "[theme]
surface = $good_surface" "[theme]
surface = $new_surface"
	expect_pixel "rewriting the file recolours the bar" "$probe_x" "$edge_margin" "$blue_rgb"
}

case_broken_file() {
	run_case broken "[theme]
surface = $new_surface" "[bar]
height = banana"
	expect_pixel "a broken file keeps the last good bar" "$probe_x" "$edge_margin" "$blue_rgb"
	expect_log_lines "a broken file logs one error line" 'config: .*shell\.conf:[0-9]*:' 1
}

case_bottom_position() {
	run_case bottom "[bar]
position = bottom" ''
	bottom_y=$((screen_height - edge_margin))
	expect_pixel "bottom bar draws at the bottom edge" "$probe_x" "$bottom_y" "$default_rgb"
	# The top edge must still be the black background.
	expect_pixel "bottom bar leaves the top edge empty" "$probe_x" "$edge_margin" "0 0 0"
}

case_palette_role() {
	run_case role "[theme]
surface_container = $green_container" ''
	expect_pixel "a palette role recolours its part of the bar" "$pill_probe_x" "$pill_probe_y" "$green_rgb"
	expect_pixel "other roles keep their defaults" "$probe_x" "$edge_margin" "$default_rgb"
}

if [ "${1:-}" = --session ]; then
	daemon_session
	exit 0
fi

begin_check config

case_default
case_live_reload
case_broken_file
case_bottom_position
case_palette_role

[ "$failures" -eq 0 ]
