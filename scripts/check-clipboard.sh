#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the clipboard history and its panel. Copies are made with
# wl-copy, read back with wl-paste, keys typed with wtype and clicks made with
# virtual-pointer; every file lives in the rig's scratch folder.
#
# Main case: text and a tiny PNG are stored; `clipboard show` draws three rows
# with a thumbnail; typing "o" leaves two rows; Down + Enter makes the older
# text the selection; a click on a row copies it; Ctrl+S stars a row and the
# Delete key removes one; `clear` keeps the starred entry; an over-cap copy is
# skipped; Enter on the launcher's calculator row copies 14.
# Restart case: only the starred entry is back. Disabled case: the verbs
# reply `disabled` and nothing is stored.
# Not covered here: an offer with the password-manager hint (wl-copy cannot add
# extra types); `clipboard/mime.zig` tests that rule.
set -eu

# Panel colour ([theme] surface_container) as "r g b".
card_rgb='38 36 45'
# The panel is 560 wide on the 1280x720 output: x 376-903 for the rows, from
# y 180. Rows start at y 248, 44 high. With 3 rows the panel ends at y 404,
# so this point in its left padding below the rows is the panel's colour.
probe_x=370
probe_y=380
# Inside the first row's thumbnail (28 px, at x 388, y 256): the red half.
thumb_x=392
thumb_y=270
thumb_rgb='255 0 0'
# Middle of the second row, and a point on the backdrop.
second_row_x=640
second_row_y=318
outside_x=100
outside_y=600
output_width=1280
output_height=720

start_wait_seconds=3
step_seconds=1
# wtype makes a new virtual keyboard each run; the shell binds it first.
wtype_wait_ms=300
main_settle_seconds=50
short_settle_seconds=10
rig_limit_seconds_main=80
# The smallest `max_entry_bytes`, and a copy larger than it.
small_cap=1024
over_cap_bytes=2000
# A 2x1 PNG: one opaque red pixel, one half transparent green pixel.
png_octal='\211\120\116\107\015\012\032\012\000\000\000\015\111\110\104\122\000\000\000\002\000\000\000\001\010\006\000\000\000\364\042\177\212\000\000\000\021\111\104\101\124\170\234\143\370\317\300\360\237\341\077\103\003\000\020\171\003\176\041\300\375\215\000\000\000\000\111\105\116\104\256\102\140\202'

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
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

# Usage: copy_text text  (what an app's "copy" does)
copy_text() {
	printf '%s' "$1" | wl-copy
	sleep "$step_seconds"
}

# Usage: paste_to name  (what the selection holds now, as text)
paste_to() {
	timeout 5 wl-paste --no-newline >"$CHECK_DIR/$1.txt" 2>/dev/null || true
}

# Usage: list_to name
list_to() {
	shell_command clipboard list >"$CHECK_DIR/$1.txt"
}

# Usage: open_panel  (shows it and waits until it is drawn)
open_panel() {
	shell_command clipboard show >/dev/null
	sleep "$step_seconds"
}

# wl-copy leaves a process serving the selection; stop each one.
stop_copiers() {
	for comm_file in /proc/[0-9]*/comm; do
		[ "$(cat "$comm_file" 2>/dev/null)" = wl-copy ] || continue
		pid=${comm_file#/proc/}
		kill "${pid%/comm}" 2>/dev/null || true
	done
}

# Runs inside the rig: the scratch environment, then the case's actions
# next to the daemon.
clipboard_session() {
	begin_session
	XDG_DATA_HOME=$CHECK_DIR/home-data
	XDG_DATA_DIRS=$CHECK_DIR/data
	XDG_STATE_HOME=$CHECK_DIR/state
	export XDG_DATA_HOME XDG_DATA_DIRS XDG_STATE_HOME
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

main_actions() {
	sleep "$start_wait_seconds"
	copy_text hello
	copy_text world
	# shellcheck disable=SC2059 # the octal escapes are the format
	printf "$png_octal" >"$CHECK_DIR/tiny.png"
	wl-copy -t image/png <"$CHECK_DIR/tiny.png"
	sleep "$step_seconds"
	list_to list-start
	open_panel
	shoot opened
	type_keys o
	shoot filtered
	type_keys -k Down -k Return
	shoot picked
	paste_to picked-paste
	# Order now: hello, image, world. A click on the second row copies the image.
	open_panel
	click "$second_row_x" "$second_row_y"
	timeout 5 wl-paste --list-types >"$CHECK_DIR/click-types.txt" 2>/dev/null || true
	# Order: image, hello, world. Star hello, then delete a fresh entry.
	open_panel
	type_keys -k Down
	type_keys -M ctrl -k s -m ctrl
	type_keys -k Escape
	copy_text scratch
	open_panel
	type_keys -k Delete
	type_keys -k Escape
	shoot escaped
	list_to list-after-delete
	shell_command clipboard clear >/dev/null
	list_to list-after-clear
	head -c "$over_cap_bytes" /dev/zero | tr '\0' a | wl-copy
	sleep "$step_seconds"
	list_to list-after-big
	shell_command launcher show >/dev/null
	sleep "$step_seconds"
	type_keys '2+3*4'
	type_keys -k Return
	paste_to calc-paste
	open_panel
	click "$outside_x" "$outside_y"
	shoot outside
	stop_copiers
	echo finished >"$CHECK_DIR/actions-done"
}

restart_actions() {
	sleep "$start_wait_seconds"
	list_to list-restart
	echo finished >"$CHECK_DIR/actions-done"
}

disabled_actions() {
	sleep "$start_wait_seconds"
	copy_text nothing
	shell_command clipboard list >"$CHECK_DIR/list-disabled.txt"
	shell_command clipboard show >"$CHECK_DIR/show-disabled.txt"
	stop_copiers
	echo finished >"$CHECK_DIR/actions-done"
}

# Usage: run_clipboard_case name config actions settle_seconds
# Cases that share a name's folder (the restart) keep its state.
run_clipboard_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR/data/applications" "$CHECK_DIR/home-data" "$CHECK_DIR/state"
	CHECK_ACTIONS=$3
	settle_seconds=$4
	export CHECK_DIR CHECK_ACTIONS
	run_case "$1" "$2" ''
}

# Usage: config_for clipboard_enabled
config_for() {
	printf '[theme]\nicon_font = Material Icons\n[clipboard]\nenabled = %s\nmax_entry_bytes = %s\n[launcher]\nenabled = true\n[animation]\nenabled = false\n' "$1" "$small_cap"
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

# Usage: expect_file_has file description pattern
expect_file_has() {
	if grep -q -- "$3" "$1" 2>/dev/null; then
		report ok "$2"
	else
		report bad "$2" "no \"$3\" in $1: $(tr '\n' ' ' <"$1" 2>/dev/null | cut -c1-160)"
	fi
}

# Usage: expect_file_lacks file description pattern
expect_file_lacks() {
	if grep -q -- "$3" "$1" 2>/dev/null; then
		report bad "$2" "found \"$3\" in $1"
	else
		report ok "$2"
	fi
}

# Usage: expect_lines file description count
expect_lines() {
	found=$(grep -c '' "$1" 2>/dev/null || true)
	if [ "$found" = "$3" ]; then
		report ok "$2"
	else
		report bad "$2" "$found lines in $1, wanted $3"
	fi
}

case_main() {
	rig_limit_seconds=$rig_limit_seconds_main
	run_clipboard_case main "$(config_for true)" main_actions "$main_settle_seconds"
	expect_file_has "$CHECK_DIR/actions-done" "every step ran inside the rig" finished
	expect_file_has "$log" "wl-copy text is recorded" 'clipboard: stored text 5B$'
	expect_file_has "$log" "a PNG is recorded" 'clipboard: stored image '
	expect_file_has "$CHECK_DIR/list-start.txt" "list shows the image first" '^0 image '
	expect_file_has "$CHECK_DIR/list-start.txt" "list shows the older text" '^2 text hello$'
	expect_file_has "$log" "show opens with three entries" 'clipboard: open (3 entries)$'
	expect_pixel_in "$CHECK_DIR/opened.ppm" "the panel is drawn with three rows" "$probe_x" "$probe_y" "$card_rgb"
	expect_pixel_in "$CHECK_DIR/opened.ppm" "the image row shows its thumbnail" "$thumb_x" "$thumb_y" "$thumb_rgb"
	expect_other_pixel_in "$CHECK_DIR/filtered.ppm" "typing o leaves two rows" "$probe_x" "$probe_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/picked.ppm" "Enter closes the panel" "$probe_x" "$probe_y" "$card_rgb"
	expect_file_has "$CHECK_DIR/picked-paste.txt" "Down and Enter re-set the older entry" '^hello$'
	expect_file_has "$log" "own selections are not stored again" 'clipboard: skipped own$'
	expect_file_has "$CHECK_DIR/click-types.txt" "a click on the image row copies it" '^image/png$'
	expect_file_has "$CHECK_DIR/list-after-delete.txt" "Ctrl+S starred hello" '^[0-9] text hello$'
	expect_file_lacks "$CHECK_DIR/list-after-delete.txt" "Delete removed the selected entry" 'scratch'
	expect_file_has "$CHECK_DIR/state/ryoku/clipboard/index" "the starred entry is saved" ''
	expect_lines "$CHECK_DIR/list-after-clear.txt" "clear keeps only the starred entry" 1
	expect_file_has "$CHECK_DIR/list-after-clear.txt" "the kept entry is hello" '^0 text hello$'
	expect_file_has "$log" "an over-cap copy is skipped" 'clipboard: skipped too_large$'
	expect_lines "$CHECK_DIR/list-after-big.txt" "the skipped copy is not in the list" 1
	expect_file_has "$CHECK_DIR/calc-paste.txt" "Enter on the calculator row copies 14" '^14$'
	expect_other_pixel_in "$CHECK_DIR/outside.ppm" "a click on the backdrop closes" "$probe_x" "$probe_y" "$card_rgb"
	expect_file_has "$log" "every open is closed" 'clipboard: closed$'
}

# Runs on the main case's state folder: only the starred entry comes back.
case_restart() {
	CHECK_DIR=$work_dir/main-extra
	CHECK_ACTIONS=restart_actions
	settle_seconds=$short_settle_seconds
	export CHECK_DIR CHECK_ACTIONS
	run_case restart "$(config_for true)" ''
	expect_file_has "$CHECK_DIR/actions-done" "the restart ran inside the rig" finished
	expect_file_has "$CHECK_DIR/list-restart.txt" "the starred entry is back after a restart" '^0 text hello$'
	expect_lines "$CHECK_DIR/list-restart.txt" "the unstarred entries are not" 1
}

case_disabled() {
	run_clipboard_case disabled "$(config_for false)" disabled_actions "$short_settle_seconds"
	expect_file_has "$CHECK_DIR/list-disabled.txt" "list replies disabled" '^disabled$'
	expect_file_has "$CHECK_DIR/show-disabled.txt" "show replies disabled" '^disabled$'
	expect_file_lacks "$log" "enabled = false stores and logs nothing" 'clipboard: '
}

if [ "${1:-}" = --session ]; then
	clipboard_session
	exit 0
fi

begin_check clipboard
[ -x "$virtual_pointer_binary" ] || {
	echo "FAIL: build $virtual_pointer_binary first (zig build virtual-pointer)"
	exit 1
}
for tool in wtype wl-copy wl-paste grim; do
	command -v "$tool" >/dev/null 2>&1 || {
		echo "SKIP: $tool is not installed"
		exit 0
	}
done

case_main
case_restart
case_disabled

[ "$failures" -eq 0 ]
