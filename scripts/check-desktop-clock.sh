#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the desktop clock: each face is drawn where the config
# says, the date line can be turned off, windows hide the clock, the minute
# tick is logged, a reload changes the face, and a disabled clock does
# nothing. The clock is drawn in the `error` colour, which nothing else in
# these screenshots uses below the bar, so its exact pixels can be counted.
set -eu

# Theme colour `error` as "r g b" (src/theme.zig).
clock_rgb='222 97 69'
# The bar covers rows 0..35; the clock boxes start below it.
below_bar_y=40
output_width=1280
output_height=720
# A face drawn at the centre must have ink in this box (the middle third of
# the output) and none in the corner boxes.
centre_box='320 960 200 520'
top_left_box="0 400 $below_bar_y 250"
bottom_right_box='880 1280 470 720'
top_left_corner_box="0 320 $below_bar_y 200"
bottom_right_corner_box='960 1280 520 720'
# The date line sits under the time: its ink starts this many rows below
# the top of the main glyphs' ink, so rows below it hold only the date.
min_ink_pixels=50

# Seconds the daemon runs before the first screenshot / between steps.
start_wait_seconds=3
step_seconds=2
# The rig stops the session after its settle time, so the settle time must
# cover every action; the limit leaves room for the screenshot and cleanup.
action_settle_seconds=20
rig_extra_seconds=15
# The minute tick case starts this many seconds before a minute boundary
# at most; the wait for the boundary is bounded by one minute.
tick_lead_seconds=4
tick_after_seconds=6
seconds_per_minute=60
tick_settle_seconds=$((seconds_per_minute + tick_lead_seconds + tick_after_seconds + start_wait_seconds + 5))

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# Prints "count min_x max_x min_y max_y" of the clock-coloured pixels of a
# PPM inside a box, or "0 0 0 0 0" when there are none.
# Usage: clock_ink file x_from x_to y_from y_to
clock_ink() {
	header=$(head -n "$ppm_header_lines" "$1")
	header_bytes=$(($(printf '%s' "$header" | wc -c) + 1))
	size=$(printf '%s\n' "$header" | sed -n 2p)
	width=${size% *}
	tail -c +$((header_bytes + 1)) "$1" |
		od -An -v -tu1 -w"$bytes_per_pixel" |
		awk -v want="$clock_rgb" -v w="$width" -v x0="$2" -v x1="$3" -v y0="$4" -v y1="$5" '
			{
				index_now = NR - 1
				x = index_now % w
				y = int(index_now / w)
				if (x < x0 || x >= x1 || y < y0 || y >= y1) next
				line = $1 " " $2 " " $3
				if (line != want) next
				n++
				if (n == 1 || x < min_x) min_x = x
				if (n == 1 || x > max_x) max_x = x
				if (n == 1 || y < min_y) min_y = y
				if (n == 1 || y > max_y) max_y = y
			}
			END { print n + 0, min_x + 0, max_x + 0, min_y + 0, max_y + 0 }'
}

# Usage: ink_count file box...   (box is four numbers: x_from x_to y_from y_to)
ink_count() {
	# shellcheck disable=SC2086 # the box is four words
	set -- "$1" $2
	clock_ink "$@" | cut -d ' ' -f 1
}

# Usage: expect_clock_ink description file box
expect_clock_ink() {
	found=$(ink_count "$2" "$3")
	if [ "$found" -ge "$min_ink_pixels" ]; then
		report ok "$1"
	else
		report bad "$1" "$found clock pixels in box $3, wanted at least $min_ink_pixels"
	fi
}

# Usage: expect_no_clock_ink description file box
expect_no_clock_ink() {
	found=$(ink_count "$2" "$3")
	if [ "$found" -eq 0 ]; then
		report ok "$1"
	else
		report bad "$1" "$found clock pixels in box $3"
	fi
}

shoot() {
	grim -t ppm "$CHECK_DIR/$1.ppm"
}

# Usage: write_config face position extra_lines
write_config() {
	printf '[desktop_clock]\nenabled = true\nface = %s\nposition = %s\ncolor = error\n%s\n' \
		"$1" "$2" "$3" >"$CHECK_CONF.new"
	mv "$CHECK_CONF.new" "$CHECK_CONF"
}

# Usage: reload_shell
reload_shell() {
	"$shell_binary" reload >/dev/null 2>&1 || true
	sleep "$step_seconds"
}

# Actions, run inside the rig after the daemon started.
action_faces() {
	for face in digital column analog minimal; do
		write_config "$face" center ''
		reload_shell
		shoot "face-$face"
	done
}

action_positions() {
	write_config digital top_left ''
	reload_shell
	shoot top_left
	write_config digital bottom_right ''
	reload_shell
	shoot bottom_right
}

action_date() {
	write_config digital center 'date = true'
	reload_shell
	shoot date_on
	write_config digital center 'date = false'
	reload_shell
	shoot date_off
}

action_window() {
	shoot before_window
	foot --title desktop-clock-check sleep 30 &
	foot_pid=$!
	session_extra_pids="$session_extra_pids $foot_pid"
	sleep "$step_seconds"
	shoot with_window
}

# Waits for the next minute boundary (less a lead), then lets the tick pass.
action_tick() {
	now_seconds=$(date +%S)
	now_seconds=${now_seconds#0}
	wait_seconds=$((seconds_per_minute - ${now_seconds:-0} - tick_lead_seconds))
	if [ "$wait_seconds" -lt 0 ]; then
		wait_seconds=$((wait_seconds + seconds_per_minute))
	fi
	sleep "$wait_seconds"
	sleep $((tick_lead_seconds + tick_after_seconds))
}

action_none() {
	sleep "$step_seconds"
}

# Runs inside the rig: the daemon, then the named action, then a stop.
clock_session() {
	begin_session
	"$shell_binary" daemon 2>"$CHECK_LOG" &
	daemon_pid=$!
	sleep "$start_wait_seconds"
	"action_$CHECK_ACTION"
}

# Usage: run_clock_case name action initial_config [settle_seconds]
# Leaves screenshots in $CHECK_DIR and the daemon log in $log.
run_clock_case() {
	case_dir=$work_dir/$1
	mkdir -p "$case_dir/ryoku"
	CHECK_DIR=$case_dir
	CHECK_ACTION=$2
	CHECK_CONF=$case_dir/ryoku/shell.conf
	CHECK_LOG=$case_dir/daemon.log
	log=$CHECK_LOG
	printf '%s\n' "$3" >"$CHECK_CONF"
	XDG_CONFIG_HOME=$case_dir \
		CHECK_BUS_PIDS="$work_dir/bus.pids" \
		"$script_dir/headless-run.sh" -o "$case_dir/rig.ppm" -w "${4:-$action_settle_seconds}" \
		-t $((${4:-$action_settle_seconds} + rig_extra_seconds)) -- "$0" --session >"$case_dir/rig.log" 2>&1 || {
		echo "rig failed for case $1" >&2
		tail -n 5 "$case_dir/rig.log" >&2
	}
	kill_recorded_buses
}

# Usage: config_for face position extra_lines
config_for() {
	printf '[desktop_clock]\nenabled = true\nface = %s\nposition = %s\ncolor = error\n%s' "$1" "$2" "$3"
}

case_faces() {
	run_clock_case faces faces "$(config_for digital center '')"
	for face in digital column analog minimal; do
		shot=$CHECK_DIR/face-$face.ppm
		expect_clock_ink "the $face face draws at the centre" "$shot" "$centre_box"
		expect_no_clock_ink "the $face face leaves the top left empty" "$shot" "$top_left_corner_box"
		expect_no_clock_ink "the $face face leaves the bottom right empty" "$shot" "$bottom_right_corner_box"
	done
	if grep -q 'desktop_clock: analog on 1 output' "$log"; then
		report ok "a reload changes the face (analog logged)"
	else
		report bad "a reload changes the face (analog logged)" "no 'analog on 1 output' line"
	fi
	if cmp -s "$CHECK_DIR/face-digital.ppm" "$CHECK_DIR/face-column.ppm"; then
		report bad "digital and column differ" "screenshots are equal"
	else
		report ok "digital and column differ"
	fi
}

case_positions() {
	run_clock_case positions positions "$(config_for digital top_left '')"
	expect_clock_ink "top_left puts ink in the top left" "$CHECK_DIR/top_left.ppm" "$top_left_box"
	expect_no_clock_ink "top_left leaves the bottom right empty" "$CHECK_DIR/top_left.ppm" "$bottom_right_corner_box"
	expect_clock_ink "bottom_right puts ink in the bottom right" "$CHECK_DIR/bottom_right.ppm" "$bottom_right_box"
	expect_no_clock_ink "bottom_right leaves the top left empty" "$CHECK_DIR/bottom_right.ppm" "$top_left_corner_box"
}

case_date() {
	run_clock_case date date "$(config_for digital center 'date = true')"
	on=$(ink_count "$CHECK_DIR/date_on.ppm" "$centre_box")
	off=$(ink_count "$CHECK_DIR/date_off.ppm" "$centre_box")
	if [ "$off" -ge "$min_ink_pixels" ] && [ "$on" -gt "$off" ]; then
		report ok "date = false removes the date line ($on -> $off pixels)"
	else
		report bad "date = false removes the date line" "with date $on pixels, without $off"
	fi
	# The date sits under the time, so the ink reaches lower with it.
	on_bottom=$(clock_ink "$CHECK_DIR/date_on.ppm" 0 "$output_width" "$below_bar_y" "$output_height" | cut -d ' ' -f 5)
	off_bottom=$(clock_ink "$CHECK_DIR/date_off.ppm" 0 "$output_width" "$below_bar_y" "$output_height" | cut -d ' ' -f 5)
	if [ "$on_bottom" -gt "$off_bottom" ]; then
		report ok "the date line is below the time"
	else
		report bad "the date line is below the time" "lowest ink row $on_bottom with date, $off_bottom without"
	fi
}

case_window() {
	run_clock_case window window "$(config_for digital center '')"
	expect_clock_ink "without a window the clock shows" "$CHECK_DIR/before_window.ppm" "$centre_box"
	expect_no_clock_ink "a foot window hides the clock" "$CHECK_DIR/with_window.ppm" "$centre_box"
}

case_tick() {
	run_clock_case tick tick "$(config_for digital center '')" "$tick_settle_seconds"
	ticks=$(grep -c 'desktop_clock: tick' "$log" || true)
	if [ "$ticks" -ge 1 ]; then
		report ok "the minute tick is logged ($ticks)"
	else
		report bad "the minute tick is logged" "no 'desktop_clock: tick' line"
	fi
}

case_disabled() {
	run_clock_case disabled none '[desktop_clock]
enabled = false
face = digital'
	expect_no_clock_ink "a disabled clock draws nothing" "$CHECK_DIR/rig.ppm" "0 $output_width $below_bar_y $output_height"
	expect_log_lines "a disabled clock logs nothing" 'desktop_clock:' 0
}

if [ "${1:-}" = --session ]; then
	clock_session
	exit 0
fi

begin_check desktop-clock
export CHECK_DIR CHECK_ACTION CHECK_CONF CHECK_LOG

case_faces
case_positions
case_date
case_window
case_disabled
case_tick

[ "$failures" -eq 0 ]
