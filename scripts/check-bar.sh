#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the default bar: tags, title and clock drawn from a fake
# Mango's state, the bar without Mango, a click on a tag, and a ticking clock.
set -eu

# Theme colours as "r g b" (src/theme.zig defaults, no config overrides).
surface_rgb='23 22 29'
pill_rgb='38 36 45'
on_surface_rgb='245 243 255'
error_rgb='222 97 69'
# An empty mark is the pill colour mixed 68% (173 of 255) towards
# on_surface_variant (154 163 200), as src/bar/modules/tags.zig does:
# channel = old + (new - old) * 173 / 255, truncated.
empty_mark_rgb='116 122 150'

# Geometry for a 36 px bar on a 1280 px output (Stage 3 Notes in the plan).
# The left pill starts at x 6 and its padding is 8, so tag slot n starts at
# 14 + 26 * (n - 1); its mark is centred, at x 27 + 26 * (n - 1).
tag_two_x=53
tag_four_x=105
tag_five_x=131
tag_three_x=79
# The marks span rows 15..20 of the bar; this row is inside them.
mark_y=17
# The centre pill is centred on x 640 and the title is a good 100 px wide, so
# this box lies inside the pill and covers the title's middle. The box is
# 12 rows tall, inside the pill (rows 5..31).
title_box='600 664 12 24'
# The right pill ends at x 1274 and holds "HH:MM" (about 40 px) plus 8 px of
# padding; this box lies inside it, covering the clock text.
clock_box='1232 1262 12 24'
# Row inside both centre and right pills, away from any text, to read a bare
# surface (no pill) in the case without a title.
bare_y=18

socket_wait_tries=5
default_settle_seconds=3
# Seconds the click session waits for the shell to draw before it clicks.
click_delay_seconds=2
# Seconds the rig waits in the click case: the delay above plus the tool's
# own waits (about 1.1 s).
click_settle_seconds=6
# Where the cursor goes for a click on tag 3 (the mark's centre).
click_x=$tag_three_x
click_y=18
# Seconds between the two clock screenshots, longer than a one second tick.
clock_gap_seconds=2
clock_settle_seconds=8
# The rig's output size, which the absolute pointer position is scaled by.
output_width=1280
output_height=720

monitors_json='{"monitors":[{"name":"HEADLESS-1","active":true,"layout_symbol":"T","active_client":{"id":1,"title":"Hello from Mango","appid":"foot"}}]}'
tags_json='{"all_tags":[{"monitor":"HEADLESS-1","tags":[{"index":1,"is_active":false,"is_urgent":false,"client_count":1},{"index":2,"is_active":true,"is_urgent":false,"client_count":1},{"index":3,"is_active":false,"is_urgent":false,"client_count":1},{"index":4,"is_active":false,"is_urgent":false,"client_count":0},{"index":5,"is_active":false,"is_urgent":true,"client_count":1}],"active_tags":[2]}]}'

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
fake_mango_binary=$script_dir/../zig-out/bin/fake-mango
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

wait_for_socket() {
	tries=0
	while [ ! -S "$1" ] && [ "$tries" -lt "$socket_wait_tries" ]; do
		sleep 1
		tries=$((tries + 1))
	done
}

# Prints how many pixels in a box differ from one colour.
# Usage: count_other_pixels file colour x_from x_to y_from y_to
count_other_pixels() {
	file=$1
	colour=$2
	row=$5
	other=0
	while [ "$row" -lt "$6" ]; do
		count=$(row_pixels "$file" "$3" "$4" "$row" | awk -v want="$colour" \
			'{ if ($0 != want) n++ } END { print n + 0 }')
		other=$((other + count))
		row=$((row + 1))
	done
	echo "$other"
}

# Prints the pixels x_from..x_to-1 of one row, one "r g b" per line.
row_pixels() {
	header=$(head -n "$ppm_header_lines" "$1")
	header_bytes=$(($(printf '%s' "$header" | wc -c) + 1))
	size=$(printf '%s\n' "$header" | sed -n 2p)
	width=${size% *}
	offset=$((header_bytes + ($4 * width + $2) * bytes_per_pixel))
	od -An -v -tu1 -j "$offset" -N $((($3 - $2) * bytes_per_pixel)) -w"$bytes_per_pixel" "$1" |
		sed 's/^ *//; s/  */ /g'
}

# Usage: expect_ink description file background x_from x_to y_from y_to
expect_ink() {
	found=$(count_other_pixels "$2" "$3" "$4" "$5" "$6" "$7")
	if [ "$found" -gt 0 ]; then
		report ok "$1"
	else
		report bad "$1" "no pixel differs from $3"
	fi
}

# Usage: expect_no_ink description file background x_from x_to y_from y_to
expect_no_ink() {
	found=$(count_other_pixels "$2" "$3" "$4" "$5" "$6" "$7")
	if [ "$found" -eq 0 ]; then
		report ok "$1"
	else
		report bad "$1" "$found pixels differ from $3"
	fi
}

# Moves a virtual pointer onto tag 3 and clicks it. The headless seat has no
# input device, so the pointer capability only exists while this tool's
# virtual pointer does; the tool waits for the shell to bind it.
click_with_virtual_pointer() {
	sleep "$click_delay_seconds"
	"$virtual_pointer_binary" "$click_x" "$click_y" "$output_width" "$output_height" \
		>"$CHECK_MANGO_DIR/click.log" 2>&1 || true
}

# Takes two screenshots a few seconds apart for the ticking clock case.
grab_two_shots() {
	sleep "$click_delay_seconds"
	grim -t ppm "$CHECK_MANGO_DIR/first.ppm"
	sleep "$clock_gap_seconds"
	grim -t ppm "$CHECK_MANGO_DIR/second.ppm"
}

# Runs inside the rig. With CHECK_MANGO_DIR set, starts the fake Mango there.
bar_session() {
	unset MANGO_INSTANCE_SIGNATURE
	if [ -n "$CHECK_MANGO_DIR" ]; then
		socket=$CHECK_MANGO_DIR/mango.sock
		"$fake_mango_binary" "$socket" "$CHECK_MANGO_DIR/monitors.json" \
			"$CHECK_MANGO_DIR/tags.json" >"$CHECK_MANGO_DIR/requests.log" 2>&1 &
		# Read by daemon_session, which stops it with the daemon.
		session_helper_pid=$!
		wait_for_socket "$socket"
		MANGO_INSTANCE_SIGNATURE=$socket
		export MANGO_INSTANCE_SIGNATURE
	fi
	case ${CHECK_ACTION:-} in
	click) click_with_virtual_pointer & ;;
	shots) grab_two_shots & ;;
	esac
	daemon_session
}

# Makes a folder with the fake Mango's state files for the next case.
use_fake_mango() {
	CHECK_MANGO_DIR=$work_dir/$1-mango
	mkdir -p "$CHECK_MANGO_DIR"
	printf '%s\n' "$monitors_json" >"$CHECK_MANGO_DIR/monitors.json"
	printf '%s\n' "$tags_json" >"$CHECK_MANGO_DIR/tags.json"
	requests=$CHECK_MANGO_DIR/requests.log
}

case_with_mango() {
	CHECK_ACTION=
	settle_seconds=$default_settle_seconds
	use_fake_mango full
	run_case full '' ''
	expect_pixel "the active tag's mark is on_surface" "$tag_two_x" "$mark_y" "$on_surface_rgb"
	expect_pixel "the urgent tag's mark is error" "$tag_five_x" "$mark_y" "$error_rgb"
	expect_pixel "an empty tag's mark is the 68% mix" "$tag_four_x" "$mark_y" "$empty_mark_rgb"
	# shellcheck disable=SC2086
	expect_ink "the centre pill shows title ink" "$shot" "$pill_rgb" $title_box
	# shellcheck disable=SC2086
	expect_ink "the right pill shows clock ink" "$shot" "$pill_rgb" $clock_box
}

case_without_mango() {
	CHECK_ACTION=
	settle_seconds=$default_settle_seconds
	CHECK_MANGO_DIR=
	run_case nomango '' ''
	expect_pixel "tag 2 is an empty dot" "$tag_two_x" "$mark_y" "$empty_mark_rgb"
	expect_pixel "tag 5 is an empty dot" "$tag_five_x" "$mark_y" "$empty_mark_rgb"
	# shellcheck disable=SC2086
	expect_no_ink "no title pill is drawn" "$shot" "$surface_rgb" 600 680 "$bare_y" $((bare_y + 1))
	# shellcheck disable=SC2086
	expect_ink "the clock is still drawn" "$shot" "$pill_rgb" $clock_box
}

case_click() {
	CHECK_ACTION=click
	settle_seconds=$click_settle_seconds
	use_fake_mango click
	if ! command -v wlrctl >/dev/null 2>&1; then
		echo "SKIP: click case, wlrctl is not installed"
		return 0
	fi
	if [ ! -x "$virtual_pointer_binary" ]; then
		echo "SKIP: click case, build the helper first with zig build virtual-pointer"
		return 0
	fi
	run_case click '' ''
	if grep -q '^dispatch view,3$' "$requests"; then
		report ok "a click on tag 3 sends dispatch view,3"
	else
		report bad "a click on tag 3 sends dispatch view,3" "no click reached the bar: $(tr '\n' ' ' <"$CHECK_MANGO_DIR/click.log" | cut -c 1-120)"
	fi
}

case_seconds() {
	CHECK_ACTION=shots
	use_fake_mango seconds
	settle_seconds=$clock_settle_seconds
	run_case seconds '[clock]
seconds = true' ''
	first=$CHECK_MANGO_DIR/first.ppm
	second=$CHECK_MANGO_DIR/second.ppm
	if [ ! -s "$first" ] || [ ! -s "$second" ]; then
		report bad "the clock ticks every second" "the session took no screenshots"
	elif cmp -s "$first" "$second"; then
		report bad "the clock ticks every second" "two screenshots ${clock_gap_seconds}s apart are equal"
	else
		report ok "the clock ticks every second"
	fi
}

if [ "${1:-}" = --session ]; then
	bar_session
	exit 0
fi

begin_check bar
[ -x "$fake_mango_binary" ] || {
	echo "FAIL: build the fake server first with zig build fake-mango"
	exit 1
}
export CHECK_MANGO_DIR CHECK_ACTION

case_with_mango
case_without_mango
case_click
case_seconds

[ "$failures" -eq 0 ]
