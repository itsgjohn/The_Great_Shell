#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the settings window. Keys come from wtype, clicks from
# the virtual pointer; every edit is read back with `settings get`, which
# answers from the config the file watcher reloaded.
#
# Cases, one daemon run each:
#   main      open on a page; a switch, a stepper, a choice, a module list,
#             a role, a text field and a refused value edit the file; Reset
#             removes a line; comments and an unknown section survive; the
#             control centre's button opens the window; a deleted file is
#             created by the next edit; Escape closes
#   disabled  `enabled = false` replies `disabled` and opens nothing
set -eu

output_width=1280
output_height=720
start_wait_seconds=3
step_seconds=1
# wtype makes a new virtual keyboard each run; the shell binds it first.
wtype_wait_ms=300
main_settle_seconds=120
main_rig_limit_seconds=160
short_settle_seconds=10
# A pixel inside the window (its own colour) and the bar strip's height.
window_rgb='38 36 45'
window_probe_x=300
window_probe_y=300
bar_strip_rows=28
# The control centre's settings button, the only one in its header: the
# panel is 380 wide, 8 px from the right edge, and starts below the bar.
button_x=1236
button_y=88

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# The config the main case starts from: comments, blank lines and a section
# the shell does not know, all of which must survive the edits.
main_config='# Hand-written notes stay.
[bar]
# keep this note
position = top
left = tags

[mystery]
odd = 1

[settings]
enabled = true

[controls]
enabled = true
sections = header
'

# Usage: shoot name
shoot() {
	env -u WAYLAND_DEBUG grim -t ppm "$CHECK_DIR/$1.ppm"
}

# Usage: shell_command args...  (the client's reply goes to stdout)
shell_command() {
	"$shell_binary" "$@" 2>/dev/null || true
}

# Usage: type_keys wtype-args...  (types, then waits for the reload)
type_keys() {
	env -u WAYLAND_DEBUG wtype -s "$wtype_wait_ms" "$@"
	sleep "$step_seconds"
}

# Usage: tab_times count  (the first Tab enters the rows, so row N needs N+1)
tab_times() {
	tab_count=0
	while [ "$tab_count" -lt "$1" ]; do
		type_keys -k Tab
		tab_count=$((tab_count + 1))
	done
}

# Usage: click x y
click() {
	env -u WAYLAND_DEBUG "$virtual_pointer_binary" "$1" "$2" "$output_width" "$output_height" >/dev/null 2>&1 || true
	sleep "$step_seconds"
}

# Usage: get_to name section.key
get_to() {
	shell_command settings get "$2" >"$CHECK_DIR/$1.txt"
}

# Usage: show_page section
show_page() {
	shell_command settings show "$1" >/dev/null
	sleep "$step_seconds"
}

# Runs inside the rig: the case's actions next to the daemon.
settings_session() {
	begin_session
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

# The bytes of the bar strip of a shot, to see whether the bar changed.
# Usage: bar_sum file
bar_sum() {
	tail -c +"$((ppm_header_lines + 1))" "$1" | head -c "$((output_width * bar_strip_rows * bytes_per_pixel))" | cksum
}

main_actions() {
	sleep "$start_wait_seconds"
	shoot before
	shell_command settings show bar >"$CHECK_DIR/show-reply.txt"
	sleep "$step_seconds"
	shoot opened

	# A switch: Space on the first row writes `enabled = true`.
	show_page launcher
	tab_times 1
	type_keys -k space
	get_to launcher_enabled launcher.enabled
	type_keys -k Escape
	shell_command launcher show >"$CHECK_DIR/launcher-reply.txt"
	sleep "$step_seconds"
	shell_command launcher hide >/dev/null
	sleep "$step_seconds"

	# Up and Down in the section list; Shift+Tab goes back a row.
	show_page bar
	type_keys -k Down
	type_keys -k Up
	show_page osd
	get_to osd_before osd.timeout_ms
	tab_times 3
	type_keys -M shift -k Tab -m shift
	type_keys -k Right
	get_to osd_stepped osd.timeout_ms
	# Delete resets the row: the line goes and the default is back.
	type_keys -k Delete
	get_to osd_reset osd.timeout_ms

	# A choice: Enter takes the next value.
	show_page notifications
	get_to corner_before notifications.corner
	tab_times 2
	type_keys -k Return
	get_to corner_after notifications.corner

	# A module list: pick clock on the add row, add it, move it up.
	show_page bar
	tab_times 6
	type_keys -k Right
	type_keys -k Return
	get_to left_added bar.left
	type_keys -k Left
	get_to left_moved bar.left
	shoot bar_moved

	# A role: Right takes the next palette role.
	show_page desktop_clock
	get_to role_before desktop_clock.color
	tab_times 10
	type_keys -k Right
	get_to role_after desktop_clock.color

	# A text field: Enter starts editing, Ctrl+U empties it, Enter commits.
	show_page screenshot
	tab_times 2
	type_keys -k Return
	type_keys -M ctrl -k u -m ctrl
	type_keys 'Shots/here'
	type_keys -k Return
	get_to directory screenshot.directory

	# A refused colour leaves the file alone and shows the reason.
	cp -f "$CHECK_CONF" "$CHECK_DIR/conf-before-refused"
	show_page theme
	tab_times 4
	type_keys -k Return
	type_keys 'zz'
	type_keys -k Return
	shoot refused
	cp -f "$CHECK_CONF" "$CHECK_DIR/conf-after-refused"
	type_keys -k Escape
	type_keys -k Escape
	cp -f "$CHECK_CONF" "$CHECK_DIR/conf-final"

	# The control centre's settings button opens the window.
	shell_command controls show >/dev/null
	sleep "$step_seconds"
	click "$button_x" "$button_y"
	shoot from_button
	type_keys -k Escape

	# A deleted file is made again by the next edit.
	rm -f "$CHECK_CONF"
	sleep "$step_seconds"
	show_page osd
	tab_times 2
	type_keys -k Right
	cp -f "$CHECK_CONF" "$CHECK_DIR/conf-recreated" 2>/dev/null || true
	type_keys -k Escape
}

disabled_actions() {
	sleep "$start_wait_seconds"
	shell_command settings show bar >"$CHECK_DIR/reply.txt"
	sleep "$step_seconds"
	shoot shown
}

# Usage: run_settings_case name config actions settle_seconds limit_seconds
run_settings_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	CHECK_ACTIONS=$3
	settle_seconds=$4
	rig_limit_seconds=$5
	export CHECK_DIR CHECK_ACTIONS
	CHECK_CONF=$work_dir/$1/ryoku/shell.conf
	export CHECK_CONF
	run_case "$1" "$2" ''
}

# Usage: expect_file_has file description pattern
expect_file_has() {
	if grep -q -- "$3" "$1" 2>/dev/null; then
		report ok "$2"
	else
		report bad "$2" "no \"$3\" in $1: $(tr '\n' ' ' <"$1" 2>/dev/null | cut -c1-120)"
	fi
}

# Usage: expect_changed description file_before file_after
expect_changed() {
	if [ "$(cat "$2" 2>/dev/null)" != "$(cat "$3" 2>/dev/null)" ]; then
		report ok "$1"
	else
		report bad "$1" "still $(cat "$3" 2>/dev/null)"
	fi
}

# The lines the edits must not touch: every line of the starting config
# except the one the module list edits and the one every edit may repeat.
untouched_lines() {
	printf '%s\n' "$main_config" | grep -vx -e 'left = tags' -e 'enabled = true'
}

case_main() {
	run_settings_case main "$main_config" main_actions "$main_settle_seconds" "$main_rig_limit_seconds"
	dir=$work_dir/main-extra
	if [ -f "$dir/show-reply.txt" ] && [ ! -s "$dir/show-reply.txt" ]; then report ok "show is answered quietly"; else report bad "show is answered quietly" "reply not empty"; fi
	expect_pixel_in_shot "$dir/opened.ppm" "the window is drawn on the Bar page" "$window_probe_x" "$window_probe_y" "$window_rgb"
	expect_log_lines "it opens on the named page" 'settings: open bar$' 4
	expect_file_has "$dir/launcher_enabled.txt" "the switch writes enabled = true" 'true'
	expect_log_lines "the launcher feature appears" 'launcher: open' 1
	expect_log_lines "Down moves to the next section" 'settings: open clock$' 1
	expect_changed "the stepper changes the OSD timeout" "$dir/osd_before.txt" "$dir/osd_stepped.txt"
	expect_log_lines "Delete resets the key" 'settings: reset osd.timeout_ms$' 1
	expect_changed "reset brings the default back" "$dir/osd_stepped.txt" "$dir/osd_reset.txt"
	expect_changed "the choice changes the corner" "$dir/corner_before.txt" "$dir/corner_after.txt"
	expect_file_has "$dir/left_added.txt" "add puts clock on the list" 'tags, clock'
	expect_file_has "$dir/left_moved.txt" "move up puts clock first" 'clock, tags'
	if [ "$(bar_sum "$dir/before.ppm")" != "$(bar_sum "$dir/bar_moved.ppm")" ]; then
		report ok "the bar is drawn differently"
	else
		report bad "the bar is drawn differently" "same pixels"
	fi
	expect_changed "the role pick changes the colour" "$dir/role_before.txt" "$dir/role_after.txt"
	expect_file_has "$dir/directory.txt" "the text field is written" 'Shots/here'
	expect_log_lines "a bad colour is refused" 'settings: refused theme.surface' 1
	if cmp -s "$dir/conf-before-refused" "$dir/conf-after-refused"; then
		report ok "a refused value leaves the file unchanged"
	else
		report bad "a refused value leaves the file unchanged" "file differs"
	fi
	expect_file_has "$dir/conf-final" "the file keeps its comments" '^# keep this note$'
	expect_file_has "$dir/conf-final" "the file keeps its unknown section" '^\[mystery\]$'
	untouched_lines >"$dir/untouched"
	kept=$(grep -Fxf "$dir/untouched" "$dir/conf-final" | grep -vx 'enabled = true' || true)
	if [ "$kept" = "$(cat "$dir/untouched")" ]; then
		report ok "untouched lines keep their order"
	else
		report bad "untouched lines keep their order" "differs"
	fi
	expect_log_lines "the control centre button opens the window" 'settings: open' 13
	expect_file_has "$dir/conf-recreated" "a deleted file is created by an edit" 'timeout_ms'
	expect_log_lines "Escape closes" 'settings: closed$' 4
}

case_disabled() {
	run_settings_case disabled '[theme]
icon_font = Material Icons' disabled_actions "$short_settle_seconds" "$rig_limit_seconds"
	dir=$work_dir/disabled-extra
	expect_file_has "$dir/reply.txt" "a disabled window replies disabled" '^disabled$'
	expect_log_lines "nothing opens" 'settings: open' 0
}

# Usage: expect_pixel_in_shot file description x y rgb
expect_pixel_in_shot() {
	got=$(read_pixel "$1" "$3" "$4")
	if [ "$got" = "$5" ]; then
		report ok "$2"
	else
		report bad "$2" "got $got, wanted $5"
	fi
}

if [ "${1:-}" = --session ]; then
	settings_session
	exit 0
fi

begin_check settings
for tool in wtype grim; do
	command -v "$tool" >/dev/null 2>&1 || {
		echo "SKIP: $tool is not installed"
		exit 0
	}
done
[ -x "$virtual_pointer_binary" ] || {
	echo "FAIL: build first (zig build virtual-pointer)"
	exit 1
}

# CHECK_ONLY names the cases to run, such as `CHECK_ONLY=disabled`.
for case_name_to_run in ${CHECK_ONLY:-main disabled}; do
	"case_$case_name_to_run"
done

[ "$failures" -eq 0 ]
