#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the dock with real windows: foot runs in the headless
# sway. Scratch desktop files and a PNG icon live in a scratch
# XDG_DATA_DIRS, the pins file in a scratch XDG_STATE_HOME. The pointer is
# the virtual pointer, fed from a fifo.
#
# Main case: foot (with an icon) and a fake `marker` app (no icon; its Exec
# touches a marker file) are pinned and drawn; resting on marker shows its
# tooltip; a foot window adds an indicator dot; with a second foot window
# focused, a click on foot activates the other one; a click on marker
# launches it; a middle click on foot opens another window; the menu unpins
# marker (state file and redraw), unpins and pins foot again, and closes
# every foot window. Auto-hide case: the dock hides after the grace, the
# bottom edge brings it back, moving away hides it again. Slide case: the
# same with animation slides. Disabled case: nothing is drawn or logged.
set -eu

output_width=1280
output_height=720
# Colours: [theme] surface_container (the plate), primary_container (the
# letter tile), surface_container_highest (the tooltip), the test icon's red.
plate_rgb='38 36 45'
tile_rgb='26 29 31'
tooltip_rgb='75 78 85'
icon_rgb='255 0 0'
# icon_size 40: cells 52 wide, 4 apart, plate padding 6, plate 64 high and
# 6 above the bottom edge (y 650-713). Two items: plate x 580-699, foot's
# cell from x 586, marker's from x 642.
foot_x=612
marker_x=668
item_y=682
plate_probe_x=583
foot_icon_x=600
tile_probe_x=651
# Foot's indicator dot, under its icon.
dot_x=612
dot_y=705
# Marker's tooltip plate (28 high, 6 above the dock: y 616-643).
tooltip_probe_x=650
tooltip_probe_y=617
# With one item the plate is x 608-671 and foot's centre is x 640. Its menu
# (3 rows of 32, padding 6) sits 6 above the dock: rows from y 542, 574, 606.
single_foot_x=640
menu_second_row_y=590
menu_third_row_y=622
# Marker's menu has 2 rows: from y 574 and 606.
marker_menu_second_row_y=621
# The bottom edge, where the trigger strip of a hidden dock is.
edge_y=719
away_y=300

start_wait_seconds=3
step_seconds=1
window_wait_seconds=2
main_settle_seconds=40
short_settle_seconds=10
rig_limit_seconds_main=70

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# Usage: shoot name
shoot() {
	grim -t ppm "$CHECK_DIR/$1.ppm"
}

# Usage: point command...  (one command to the virtual pointer)
point() {
	echo "$*" >"$CHECK_DIR/pointer.in"
}

# Usage: click_at x y [button]
click_at() {
	point move "$1" "$2"
	point click "${3:-left}"
	sleep "$step_seconds"
}

# Usage: window title  (starts a foot window and records its pid)
window() {
	foot -T "$1" >/dev/null 2>&1 &
	echo "$!" >>"$CHECK_DIR/foot.pids"
	sleep "$window_wait_seconds"
}

# Usage: sway_command args...  (talks to the rig's sway)
sway_command() {
	for socket in "$XDG_RUNTIME_DIR"/sway-ipc.*.sock; do
		SWAYSOCK=$socket swaymsg "$@"
		return
	done
	return 1
}

# Usage: count_foot_windows file
count_foot_windows() {
	sway_command -t get_tree 2>/dev/null | grep -c '"app_id": "foot"' >"$1" || true
}

# Closes every foot window the case started or launched.
close_windows() {
	sway_command '[app_id="foot"] kill' >/dev/null 2>&1 || true
	if [ -f "$CHECK_DIR/foot.pids" ]; then
		# shellcheck disable=SC2046 # one pid per word
		kill $(cat "$CHECK_DIR/foot.pids") 2>/dev/null || true
	fi
}

# Usage: write_test_png file
# Writes a 2x1 PNG: one opaque red pixel, one half see-through green one.
write_test_png() {
	{
		printf '\211\120\116\107\015\012\032\012\000\000\000\015\111\110\104\122'
		printf '\000\000\000\002\000\000\000\001\010\006\000\000\000\364\042\177'
		printf '\212\000\000\000\021\111\104\101\124\170\234\143\370\317\300\360'
		printf '\237\341\077\103\003\000\020\171\003\176\041\300\375\215\000\000'
		printf '\000\000\111\105\116\104\256\102\140\202'
	} >"$1"
}

# The scratch apps: foot with the test icon, marker without one.
make_apps() {
	mkdir -p "$CHECK_DIR/data/applications" "$CHECK_DIR/data/icons/hicolor/32x32/apps" \
		"$CHECK_DIR/home-data" "$CHECK_DIR/state"
	write_test_png "$CHECK_DIR/data/icons/hicolor/32x32/apps/dock-test-icon.png"
	printf '[Desktop Entry]\nType=Application\nName=Foot\nExec=foot\nIcon=dock-test-icon\n' \
		>"$CHECK_DIR/data/applications/foot.desktop"
	printf '[Desktop Entry]\nType=Application\nName=Marker Tool\nExec=sh -c "touch %s/marker-ran"\n' \
		"$CHECK_DIR" >"$CHECK_DIR/data/applications/marker.desktop"
}

# Runs inside the rig: the scratch environment, the pointer, then the
# case's actions next to the daemon.
dock_session() {
	begin_session
	XDG_DATA_HOME=$CHECK_DIR/home-data
	XDG_DATA_DIRS=$CHECK_DIR/data
	XDG_STATE_HOME=$CHECK_DIR/state
	export XDG_DATA_HOME XDG_DATA_DIRS XDG_STATE_HOME
	mkfifo "$CHECK_DIR/pointer.in"
	# Read-write open, so starting does not wait for a writer.
	"$virtual_pointer_binary" --stdin "$output_width" "$output_height" \
		<>"$CHECK_DIR/pointer.in" >"$CHECK_DIR/pointer.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

main_actions() {
	trap close_windows EXIT
	sleep "$start_wait_seconds"
	shoot pinned
	point move "$marker_x" "$item_y"
	sleep "$step_seconds"
	shoot tooltip
	point move "$output_width" "$away_y"
	window dock-one
	shoot running
	window dock-two
	click_at "$foot_x" "$item_y"
	if sway_command '[con_id=__focused__ title="^dock-one$"] nop' >/dev/null 2>&1; then
		echo dock-one >"$CHECK_DIR/focused.txt"
	fi
	click_at "$marker_x" "$item_y"
	click_at "$foot_x" "$item_y" middle
	sleep "$window_wait_seconds"
	count_foot_windows "$CHECK_DIR/windows-launched.txt"
	click_at "$marker_x" "$item_y" right
	click_at "$marker_x" "$marker_menu_second_row_y"
	cp "$CHECK_DIR/state/ryoku/dock-pins" "$CHECK_DIR/pins-after-unpin.txt" 2>/dev/null || echo missing >"$CHECK_DIR/pins-after-unpin.txt"
	point move "$output_width" "$away_y"
	sleep "$step_seconds"
	shoot unpinned
	click_at "$single_foot_x" "$item_y" right
	click_at "$single_foot_x" "$menu_second_row_y"
	cp "$CHECK_DIR/state/ryoku/dock-pins" "$CHECK_DIR/pins-without-foot.txt" 2>/dev/null || echo missing >"$CHECK_DIR/pins-without-foot.txt"
	click_at "$single_foot_x" "$item_y" right
	click_at "$single_foot_x" "$menu_second_row_y"
	click_at "$single_foot_x" "$item_y" right
	click_at "$single_foot_x" "$menu_third_row_y"
	sleep "$window_wait_seconds"
	count_foot_windows "$CHECK_DIR/windows-closed.txt"
	echo finished >"$CHECK_DIR/actions-done"
}

hide_actions() {
	sleep "$start_wait_seconds"
	shoot hidden
	point move "$foot_x" "$edge_y"
	sleep "$step_seconds"
	point move "$foot_x" "$item_y"
	sleep "$step_seconds"
	shoot revealed
	point move "$foot_x" "$away_y"
	sleep "$step_seconds"
	shoot hidden-again
}

still_actions() {
	sleep "$start_wait_seconds"
	shoot still
}

# Usage: run_dock_case name config actions settle_seconds
run_dock_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	make_apps
	CHECK_ACTIONS=$3
	settle_seconds=$4
	export CHECK_DIR CHECK_ACTIONS
	run_case "$1" "$2" ''
}

# Usage: config_for enabled auto_hide animation
config_for() {
	printf '[dock]\nenabled = %s\npinned = foot, marker\nauto_hide = %s\n[animation]\nenabled = %s\n' "$1" "$2" "$3"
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

# Usage: expect_file_is file description text
expect_file_is() {
	got=$(tr '\n' ' ' <"$1" 2>/dev/null || true)
	if [ "$got" = "$3" ]; then
		report ok "$2"
	else
		report bad "$2" "got \"$got\", wanted \"$3\""
	fi
}

case_main() {
	rig_limit_seconds=$rig_limit_seconds_main
	run_dock_case main "$(config_for true false false)" main_actions "$main_settle_seconds"
	shots=$CHECK_DIR
	expect_file_is "$shots/actions-done" "every step ran inside the rig" 'finished '
	expect_log_lines "the two pins make two items" 'dock: 2 item(s)$' 1
	expect_pixel_in "$shots/pinned.ppm" "the plate is drawn at the bottom centre" "$plate_probe_x" "$item_y" "$plate_rgb"
	expect_pixel_in "$shots/pinned.ppm" "foot shows its icon" "$foot_icon_x" "$item_y" "$icon_rgb"
	expect_pixel_in "$shots/pinned.ppm" "marker shows a letter tile" "$tile_probe_x" "$item_y" "$tile_rgb"
	expect_pixel_in "$shots/pinned.ppm" "no app runs, so no dot" "$dot_x" "$dot_y" "$plate_rgb"
	expect_pixel_in "$shots/tooltip.ppm" "resting on marker shows its tooltip" "$tooltip_probe_x" "$tooltip_probe_y" "$tooltip_rgb"
	expect_other_pixel_in "$shots/running.ppm" "a foot window adds its dot" "$dot_x" "$dot_y" "$plate_rgb"
	expect_log_lines "a click on running foot activates it" 'dock: activate foot$' 1
	expect_file_is "$shots/focused.txt" "the click focused the other foot window" 'dock-one '
	expect_log_lines "a click on marker launches it" 'dock: launch marker$' 1
	if [ -e "$shots/marker-ran" ]; then report ok "marker ran"; else report bad "marker ran" "no marker file"; fi
	expect_log_lines "a middle click launches foot" 'dock: launch foot$' 1
	expect_file_is "$shots/windows-launched.txt" "the middle click opened a third window" '3 '
	expect_log_lines "the menu unpins marker" 'dock: unpin marker$' 1
	expect_file_is "$shots/pins-after-unpin.txt" "the pins file lost marker" 'foot '
	expect_other_pixel_in "$shots/unpinned.ppm" "marker is gone from the dock" "$tile_probe_x" "$item_y" "$tile_rgb"
	expect_log_lines "unpinned, the dock has one item" 'dock: 1 item(s)$' 1
	expect_log_lines "the menu unpins foot" 'dock: unpin foot$' 1
	expect_file_is "$shots/pins-without-foot.txt" "the pins file is empty then" ''
	expect_log_lines "the menu pins foot again" 'dock: pin foot$' 1
	expect_file_is "$shots/state/ryoku/dock-pins" "the pins file has foot again" 'foot '
	expect_log_lines "the menu closes foot" 'dock: close foot$' 1
	expect_file_is "$shots/windows-closed.txt" "every foot window closed" '0 '
}

case_auto_hide() {
	run_dock_case auto-hide "$(config_for true true false)" hide_actions "$short_settle_seconds"
	expect_pixel_in "$CHECK_DIR/hidden.ppm" "the auto-hiding dock hides" "$plate_probe_x" "$item_y" "$(read_pixel "$CHECK_DIR/hidden.ppm" 1 "$item_y")"
	expect_pixel_in "$CHECK_DIR/revealed.ppm" "the bottom edge brings it back" "$plate_probe_x" "$item_y" "$plate_rgb"
	expect_other_pixel_in "$CHECK_DIR/hidden-again.ppm" "moving away hides it again" "$plate_probe_x" "$item_y" "$plate_rgb"
	expect_log_lines "it hid twice" 'dock: hidden$' 2
	expect_log_lines "it showed once" 'dock: shown$' 1
	expect_log_lines "without animation it does not slide" 'anim: start dock' 0
}

case_slide() {
	run_dock_case slide "$(config_for true true true)" hide_actions "$short_settle_seconds"
	expect_other_pixel_in "$CHECK_DIR/hidden.ppm" "the sliding dock ends hidden" "$plate_probe_x" "$item_y" "$plate_rgb"
	expect_pixel_in "$CHECK_DIR/revealed.ppm" "it slides back in place" "$plate_probe_x" "$item_y" "$plate_rgb"
	expect_log_lines "it slides out twice" 'anim: start dock out$' 2
}

case_disabled() {
	run_dock_case disabled "$(config_for false false false)" still_actions "$short_settle_seconds"
	expect_log_lines "enabled = false logs nothing" 'dock: ' 0
	expect_other_pixel_in "$CHECK_DIR/still.ppm" "enabled = false draws no dock" "$plate_probe_x" "$item_y" "$plate_rgb"
}

# Fails when a foot process is still running.
expect_no_foot_left() {
	left=0
	for comm_file in /proc/[0-9]*/comm; do
		if [ "$(cat "$comm_file" 2>/dev/null)" = foot ]; then
			left=$((left + 1))
		fi
	done
	if [ "$left" -eq 0 ]; then
		report ok "no foot window is left running"
	else
		report bad "no foot window is left running" "$left left"
	fi
}

if [ "${1:-}" = --session ]; then
	dock_session
	exit 0
fi

begin_check dock
[ -x "$virtual_pointer_binary" ] || {
	echo "FAIL: build $virtual_pointer_binary first (zig build virtual-pointer)"
	exit 1
}
command -v foot >/dev/null 2>&1 || {
	echo "SKIP: foot is not installed"
	exit 0
}

case_main
case_auto_hide
case_slide
case_disabled
expect_no_foot_left

[ "$failures" -eq 0 ]
