#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the overview, against a fake Mango that lists five
# windows over tags 1, 2 and 5 (and logs every request) and scratch desktop
# files with PNG icons in a scratch XDG_DATA_DIRS. Keys are typed with wtype,
# clicks made with virtual-pointer.
#
# Main case (the bar watches Mango): `overview show` logs the window count
# and draws the grid (occupied, empty and active cells, an app icon);
# Escape closes; Right + Enter shows tag 2; `5` shows tag 5; Tab + Enter
# shows tag 1 and focuses its first window; a click on a window shows its tag
# and focuses it; a click on the backdrop closes.
# Unwatched case (no tags or title on the bar): the overview asks Mango for
# the monitors itself and draws the same grid.
# Disabled case: the verbs reply `disabled`, nothing is drawn or logged.
set -eu

# Cell fills as "r g b": the selected (active) tag 1 (surface_container_highest),
# occupied tag 2 (surface_container_high), empty tag 3
# (surface_container_low), the active outline (primary) and the red half of
# the test icon.
selected_rgb='75 78 85'
occupied_rgb='61 65 68'
empty_rgb='26 29 31'
outline_rgb='226 52 42'
icon_rgb='255 0 0'
# The 1280x720 output holds a 944x647 panel at x 168, y 36 with 288x189
# cells, 304 apart across and 205 down. Probes in the header rows of tags
# 1, 2 and 3, and on tag 1's left outline.
header_y=74
tag1_x=442
tag2_x=740
tag3_x=1040
outline_x=193
outline_y=120
# Tag 1's first window (foot, left half) has its icon centred in a 136x153
# box at x 200, y 88.
icon_x=258
icon_y=164
# Tag 5's floating window (chat) as a box at x 572, y 331, 136x76.
floating_x=640
floating_y=369
outside_x=60
outside_y=600
output_width=1280
output_height=720

start_wait_seconds=3
step_seconds=1
fake_start_seconds=1
socket_wait_tries=5
# wtype makes a new virtual keyboard each run; the shell binds it first.
wtype_wait_ms=300
main_settle_seconds=40
short_settle_seconds=20
rig_limit_seconds_main=75

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
fake_mango_binary=$script_dir/../zig-out/bin/fake-mango
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# Usage: shoot name
shoot() {
	grim -t ppm "$CHECK_DIR/$1.ppm"
}

# Usage: shell_command args...  (the client's reply goes to stdout)
shell_command() {
	"$shell_binary" "$@" 2>/dev/null || true
}

# Usage: type_keys wtype-args...  (types, then waits for the shell)
type_keys() {
	wtype -s "$wtype_wait_ms" "$@"
	sleep "$step_seconds"
}

# Usage: click x y
click() {
	"$virtual_pointer_binary" "$1" "$2" "$output_width" "$output_height" >/dev/null 2>&1 || true
	sleep "$step_seconds"
}

open_overview() {
	shell_command overview show >/dev/null
	sleep "$step_seconds"
}

wait_for_socket() {
	tries=0
	while [ ! -S "$1" ] && [ "$tries" -lt "$socket_wait_tries" ]; do
		sleep 1
		tries=$((tries + 1))
	done
}

# Usage: write_test_png file
# Writes a 2x1 PNG: one opaque red pixel, one half see-through green one
# (the same picture as `test_png` in src/image/png.zig).
write_test_png() {
	{
		printf '\211\120\116\107\015\012\032\012\000\000\000\015\111\110\104\122'
		printf '\000\000\000\002\000\000\000\001\010\006\000\000\000\364\042\177'
		printf '\212\000\000\000\021\111\104\101\124\170\234\143\370\317\300\360'
		printf '\237\341\077\103\003\000\020\171\003\176\041\300\375\215\000\000'
		printf '\000\000\111\105\116\104\256\102\140\202'
	} >"$1"
}

# Usage: write_app id icon
write_app() {
	printf '[Desktop Entry]\nType=Application\nName=%s\nExec=true\nIcon=%s\n' \
		"$1" "$2" >"$CHECK_DIR/data/applications/$1.desktop"
}

# The scratch apps: foot has the test icon, the others have none.
write_apps() {
	mkdir -p "$CHECK_DIR/data/applications" "$CHECK_DIR/data/icons/hicolor/32x32/apps"
	write_test_png "$CHECK_DIR/data/icons/hicolor/32x32/apps/term-icon.png"
	write_app foot term-icon
	write_app code code-icon
}

# Runs inside the rig: the fake Mango with the client list, then the case's
# actions next to the daemon.
overview_session() {
	begin_session
	XDG_DATA_HOME=$CHECK_DIR/home-data
	XDG_DATA_DIRS=$CHECK_DIR/data
	export XDG_DATA_HOME XDG_DATA_DIRS
	"$fake_mango_binary" --clients "$CHECK_DIR/clients.json" "$CHECK_DIR/mango.sock" \
		"$CHECK_DIR/monitors.json" "$CHECK_DIR/tags.json" >"$CHECK_DIR/mango-requests.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	wait_for_socket "$CHECK_DIR/mango.sock"
	MANGO_INSTANCE_SIGNATURE=$CHECK_DIR/mango.sock
	export MANGO_INSTANCE_SIGNATURE
	sleep "$fake_start_seconds"
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

main_actions() {
	sleep "$start_wait_seconds"
	shell_command overview show >"$CHECK_DIR/show-reply.txt"
	sleep "$step_seconds"
	shoot opened
	type_keys -k Escape
	shoot escaped
	open_overview
	type_keys -k Right -k Return
	open_overview
	type_keys 5
	open_overview
	type_keys -k Tab -k Return
	open_overview
	click "$floating_x" "$floating_y"
	open_overview
	click "$outside_x" "$outside_y"
	shoot outside
	echo finished >"$CHECK_DIR/actions-done"
}

single_show_actions() {
	sleep "$start_wait_seconds"
	shell_command overview show >"$CHECK_DIR/show-reply.txt"
	sleep "$step_seconds"
	shoot opened
	shell_command overview hide >/dev/null
	echo finished >"$CHECK_DIR/actions-done"
}

disabled_actions() {
	sleep "$start_wait_seconds"
	shell_command overview show >"$CHECK_DIR/show-reply.txt"
	shell_command overview toggle >"$CHECK_DIR/toggle-reply.txt"
	shell_command overview hide >"$CHECK_DIR/hide-reply.txt"
	sleep "$step_seconds"
	shoot single
	echo finished >"$CHECK_DIR/actions-done"
}

# Usage: run_overview_case name config actions settle_seconds
run_overview_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	printf '%s\n' "$monitors_json" >"$CHECK_DIR/monitors.json"
	printf '%s\n' "$tags_json" >"$CHECK_DIR/tags.json"
	printf '%s\n' "$clients_json" >"$CHECK_DIR/clients.json"
	write_apps
	CHECK_ACTIONS=$3
	settle_seconds=$4
	export CHECK_DIR CHECK_ACTIONS
	run_case "$1" "$2" ''
}

# Usage: expect_pixel_in file description x y rgb
expect_pixel_in() {
	got=$(read_pixel "$1" "$3" "$4")
	if [ "$got" = "$5" ]; then
		report ok "$2"
	else
		report bad "$2" "got $got, wanted $5"
	fi
}

# Usage: expect_other_pixel_in file description x y rgb
expect_other_pixel_in() {
	got=$(read_pixel "$1" "$3" "$4")
	if [ "$got" != "$5" ]; then
		report ok "$2"
	else
		report bad "$2" "got $got, wanted anything else"
	fi
}

# Usage: expect_file_lines file description pattern count
expect_file_lines() {
	found=$(grep -c -- "$3" "$1" 2>/dev/null || true)
	if [ "$found" = "$4" ]; then
		report ok "$2"
	else
		report bad "$2" "found $found lines of \"$3\" in $1, wanted $4"
	fi
}

# Usage: expect_file_has file description pattern
expect_file_has() {
	expect_file_lines "$1" "$2" "$3" 1
}

# Usage: expect_empty file description
expect_empty() {
	if [ -e "$1" ] && [ ! -s "$1" ]; then
		report ok "$2"
	else
		report bad "$2" "$1 is missing or not empty"
	fi
}

# Usage: expect_exists file description
expect_exists() {
	if [ -e "$1" ]; then
		report ok "$2"
	else
		report bad "$2" "$1 is missing"
	fi
}

# Usage: expect_grid file  (the grid as the fake Mango describes it)
expect_grid() {
	expect_pixel_in "$1" "the active tag 1 is selected" "$tag1_x" "$header_y" "$selected_rgb"
	expect_pixel_in "$1" "tag 2 is drawn occupied" "$tag2_x" "$header_y" "$occupied_rgb"
	expect_pixel_in "$1" "tag 3 is drawn empty" "$tag3_x" "$header_y" "$empty_rgb"
	expect_pixel_in "$1" "the active tag is outlined" "$outline_x" "$outline_y" "$outline_rgb"
	expect_pixel_in "$1" "the foot window shows its app icon" "$icon_x" "$icon_y" "$icon_rgb"
}

case_main() {
	rig_limit_seconds=$rig_limit_seconds_main
	run_overview_case main "$(config_for true '')" main_actions "$main_settle_seconds"
	requests=$CHECK_DIR/mango-requests.log
	expect_exists "$CHECK_DIR/actions-done" "every step ran inside the rig"
	expect_empty "$CHECK_DIR/show-reply.txt" "show succeeds (the client prints nothing for ok)"
	expect_log_lines "show logs the window count" 'overview: open (5 windows)$' 6
	expect_log_lines "every open is closed once" 'overview: closed$' 6
	expect_grid "$CHECK_DIR/opened.ppm"
	expect_other_pixel_in "$CHECK_DIR/escaped.ppm" "Escape closes" "$tag3_x" "$header_y" "$empty_rgb"
	expect_file_has "$requests" "Right + Enter shows tag 2" '^dispatch view,2$'
	expect_file_lines "$requests" "the 5 key and the click show tag 5" '^dispatch view,5$' 2
	expect_file_has "$requests" "Tab + Enter shows tag 1" '^dispatch view,1$'
	expect_file_has "$requests" "Tab + Enter focuses the first window" '^dispatch client,11,focusid$'
	expect_file_has "$requests" "a click on a window focuses it" '^dispatch client,15,focusid$'
	expect_log_lines "the focus is logged" 'overview: focus 15$' 1
	expect_file_lines "$requests" "the watched state is used, not asked" '^get all-monitors$' 0
	expect_other_pixel_in "$CHECK_DIR/outside.ppm" "a click on the backdrop closes" "$tag3_x" "$header_y" "$empty_rgb"
	expect_log_lines "nothing leaked" 'leak' 0
}

case_unwatched() {
	run_overview_case unwatched "$(config_for true 'left = clock')" single_show_actions "$short_settle_seconds"
	expect_exists "$CHECK_DIR/actions-done" "every step ran inside the rig"
	expect_file_has "$CHECK_DIR/mango-requests.log" "without the bar's watch the monitors are asked" '^get all-monitors$'
	expect_log_lines "show logs the window count" 'overview: open (5 windows)$' 1
	expect_grid "$CHECK_DIR/opened.ppm"
}

case_disabled() {
	run_overview_case disabled "$(config_for false '')" disabled_actions "$short_settle_seconds"
	expect_file_has "$CHECK_DIR/show-reply.txt" "show replies disabled" '^disabled$'
	expect_file_has "$CHECK_DIR/toggle-reply.txt" "toggle replies disabled" '^disabled$'
	expect_file_has "$CHECK_DIR/hide-reply.txt" "hide replies disabled" '^disabled$'
	expect_log_lines "enabled = false logs nothing" 'overview: ' 0
	expect_file_lines "$CHECK_DIR/mango-requests.log" "enabled = false asks Mango for no windows" '^get all-clients$' 0
	expect_other_pixel_in "$CHECK_DIR/single.ppm" "enabled = false draws no grid" "$tag3_x" "$header_y" "$empty_rgb"
}

# Usage: config_for enabled bar_line
config_for() {
	printf '[bar]\n%s\ncenter =\n[overview]\nenabled = %s\n' "${2:-left = tags}" "$1"
}

if [ "${1:-}" = --session ]; then
	overview_session
	exit 0
fi

# The fake Mango's state: one 1280x720 monitor on tag 1, five windows on it
# over tags 1, 2 and 5 (one of them floating), and one on another monitor.
monitors_json='{"monitors":[{"name":"HEADLESS-1","active":true,"layout_symbol":"T","x":0,"y":0,"width":1280,"height":720,"active_client":{"id":11,"title":"term","appid":"foot"}}]}'
tags_json='{"all_tags":[{"monitor":"HEADLESS-1","tags":[{"index":1,"is_active":true,"is_urgent":false,"client_count":2}],"active_tags":[1]}]}'
clients_json='{"clients":[{"id":11,"title":"term","appid":"foot","monitor":"HEADLESS-1","tags":[1],"x":0,"y":0,"width":640,"height":720},{"id":12,"title":"editor","appid":"code","monitor":"HEADLESS-1","tags":[1],"x":640,"y":0,"width":640,"height":720},{"id":13,"title":"web","appid":"firefox","monitor":"HEADLESS-1","tags":[2],"x":0,"y":0,"width":1280,"height":720},{"id":14,"title":"music","appid":"mpv","monitor":"HEADLESS-1","tags":[5],"x":0,"y":0,"width":1280,"height":720},{"id":15,"title":"chat","appid":"chat","monitor":"HEADLESS-1","tags":[5],"is_floating":true,"x":320,"y":180,"width":640,"height":360},{"id":16,"title":"elsewhere","appid":"foot","monitor":"OTHER-1","tags":[3],"x":1280,"y":0,"width":1280,"height":720}]}'

begin_check overview
for needed in "$virtual_pointer_binary" "$fake_mango_binary"; do
	[ -x "$needed" ] || {
		echo "FAIL: build $needed first (zig build virtual-pointer fake-mango)"
		exit 1
	}
done
command -v wtype >/dev/null 2>&1 || {
	echo "SKIP: wtype is not installed"
	exit 0
}

case_main
case_unwatched
case_disabled

[ "$failures" -eq 0 ]
