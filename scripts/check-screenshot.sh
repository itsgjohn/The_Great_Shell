#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the screenshot tool. The wallpaper is a two-colour test
# picture (left half one colour, right half another), so every saved pixel
# is known. Drags are made with virtual-pointer, keys typed with wtype, and
# saved PNGs read with png-probe. A fake Mango gives window geometry.
#
# Main case: a region drag + Enter saves exactly the dragged pixels; a
# changed wallpaper under an open overlay is not seen (the frame stays
# frozen); a click in output mode saves the whole output, one in window
# mode the window under it; a rectangle mark and a redaction show in the
# saved picture; Escape saves nothing and logs `cancelled`; `screenshot
# output --now` saves with no UI, is copied to the clipboard (wl-paste
# returns the same bytes) and announced by a notification.
# Disabled case: the verbs reply `disabled` and nothing is captured.
set -eu

# The test pictures as rrggbb, and the same as "r g b".
left_hex=c03030
right_hex=3060c0
changed_hex=30c030
left_rgb='192 48 48'
right_rgb='48 96 192'
changed_rgb='48 192 48'
# `[theme] primary`'s default, the colour of the marks.
primary_rgb='226 52 42'
output_width=1280
output_height=720
# A point low on the left half, away from the bar and notification cards.
low_left_x=100
low_left_y=600

start_wait_seconds=3
step_seconds=1
fake_start_seconds=1
socket_wait_tries=5
# wtype makes a new virtual keyboard each run; the shell binds it first.
wtype_wait_ms=300
main_settle_seconds=60
short_settle_seconds=12
rig_limit_seconds_main=100

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
fake_mango_binary=$script_dir/../zig-out/bin/fake-mango
make_image=$script_dir/../zig-out/bin/make-test-image
png_probe=$script_dir/../zig-out/bin/png-probe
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

# Usage: point command...  (one command to the virtual pointer)
point() {
	echo "$*" >"$CHECK_DIR/pointer.in"
}

# Usage: drag from_x from_y to_x to_y
drag() {
	point move "$1" "$2"
	point press
	point move $((($1 + $3) / 2)) $((($2 + $4) / 2))
	point move "$3" "$4"
	point release
	sleep "$step_seconds"
}

# Usage: click_at x y
click_at() {
	point move "$1" "$2"
	point click
	sleep "$step_seconds"
}

# Usage: open_tool mode  (the reply goes to reply-<mode>.txt)
open_tool() {
	shell_command screenshot "$1" >>"$CHECK_DIR/reply-$1.txt"
	sleep "$step_seconds"
}

# Usage: take_saved name
# Moves the pictures saved since the last call to <name>.png, so pictures
# saved within one second (same file name) never overwrite each other.
take_saved() {
	sleep "$step_seconds"
	for saved in "$CHECK_DIR"/shots/*.png; do
		[ -e "$saved" ] && mv -f "$saved" "$CHECK_DIR/$1.png"
	done
	return 0
}

wait_for_socket() {
	tries=0
	while [ ! -S "$1" ] && [ "$tries" -lt "$socket_wait_tries" ]; do
		sleep 1
		tries=$((tries + 1))
	done
}

# Runs inside the rig: a private session bus (notifications), the fake
# Mango, the pointer, then the case's actions next to the daemon.
screenshot_session() {
	begin_session
	start_private_bus "$CHECK_DIR/bus-address"
	DBUS_SESSION_BUS_ADDRESS=$private_bus_address
	export DBUS_SESSION_BUS_ADDRESS
	"$fake_mango_binary" --clients "$CHECK_DIR/clients.json" "$CHECK_DIR/mango.sock" \
		"$CHECK_DIR/monitors.json" "$CHECK_DIR/tags.json" >"$CHECK_DIR/mango-requests.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	wait_for_socket "$CHECK_DIR/mango.sock"
	MANGO_INSTANCE_SIGNATURE=$CHECK_DIR/mango.sock
	export MANGO_INSTANCE_SIGNATURE
	mkfifo "$CHECK_DIR/pointer.in"
	# Read-write open, so starting does not wait for a writer.
	"$virtual_pointer_binary" --stdin "$output_width" "$output_height" \
		<>"$CHECK_DIR/pointer.in" >"$CHECK_DIR/pointer.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	sleep "$fake_start_seconds"
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

main_actions() {
	sleep "$start_wait_seconds"
	# Region: drag 100x100 over the middle line, Enter saves.
	open_tool region
	shoot opened
	drag 600 300 700 400
	shoot selected
	type_keys -k Return
	take_saved region
	# Frozen: the wallpaper changes under the open overlay.
	open_tool region
	shell_command wallpaper set "$CHECK_DIR/changed.png" >/dev/null
	sleep "$step_seconds"
	shoot frozen
	drag 100 300 300 400
	type_keys -k Return
	take_saved frozen
	shoot unfrozen
	shell_command wallpaper set "$CHECK_DIR/halves.png" >/dev/null
	sleep "$step_seconds"
	# Output and window: a click saves at once.
	open_tool output
	click_at 300 300
	take_saved output
	open_tool window
	click_at 150 150
	take_saved window
	# Marks: a rectangle (R) and a redaction (X) over the middle line.
	open_tool region
	drag 500 200 800 500
	type_keys r
	drag 520 220 600 300
	type_keys x
	drag 600 350 700 450
	shoot annotated
	type_keys -k Return
	take_saved annotated
	# Escape saves nothing.
	open_tool region
	drag 100 100 200 200
	type_keys -k Escape
	sleep "$step_seconds"
	ls "$CHECK_DIR/shots" >"$CHECK_DIR/after-escape.txt"
	shoot escaped
	# --now: no UI, copied and announced.
	shell_command screenshot output --now >"$CHECK_DIR/now-reply.txt"
	take_saved now
	timeout 5 wl-paste -t image/png >"$CHECK_DIR/pasted.png" 2>/dev/null || true
	shell_command notifications list >"$CHECK_DIR/notifications.txt"
	echo finished >"$CHECK_DIR/actions-done"
}

disabled_actions() {
	sleep "$start_wait_seconds"
	shell_command screenshot region >"$CHECK_DIR/reply-region.txt"
	shell_command screenshot output --now >"$CHECK_DIR/now-reply.txt"
	echo finished >"$CHECK_DIR/actions-done"
}

# Usage: run_screenshot_case name enabled actions settle_seconds
run_screenshot_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR/shots"
	printf '%s\n' "$monitors_json" >"$CHECK_DIR/monitors.json"
	printf '%s\n' "$tags_json" >"$CHECK_DIR/tags.json"
	printf '%s\n' "$clients_json" >"$CHECK_DIR/clients.json"
	"$make_image" png "$CHECK_DIR/halves.png" "$output_width" "$output_height" "$left_hex" "$right_hex"
	"$make_image" png "$CHECK_DIR/changed.png" "$output_width" "$output_height" "$changed_hex" "$changed_hex"
	CHECK_ACTIONS=$3
	settle_seconds=$4
	export CHECK_DIR CHECK_ACTIONS
	XDG_STATE_HOME=$CHECK_DIR/state XDG_CACHE_HOME=$CHECK_DIR/cache
	export XDG_STATE_HOME XDG_CACHE_HOME
	run_case "$1" "$(config_for "$2")" ''
}

# Usage: config_for enabled
config_for() {
	printf '[screenshot]\nenabled = %s\ndirectory = %s\n' "$1" "$CHECK_DIR/shots"
	printf '[wallpaper]\nenabled = true\npath = %s\n' "$CHECK_DIR/halves.png"
	printf '[notifications]\nenabled = true\ntimeout_ms = 1000\n[animation]\nenabled = false\n'
}

# Usage: expect_png file description size [x y rgb]...
# Checks a saved picture's size and the colours at the given points.
expect_png() {
	png_file=$1
	description=$2
	wanted_size=$3
	shift 3
	if [ ! -s "$png_file" ]; then
		report bad "$description" "$png_file was not saved"
		return 0
	fi
	got_size=$("$png_probe" "$png_file" | head -n 1)
	if [ "$got_size" = "$wanted_size" ]; then
		report ok "$description: size $wanted_size"
	else
		report bad "$description: size" "got $got_size, wanted $wanted_size"
	fi
	while [ $# -ge 3 ]; do
		got=$("$png_probe" "$png_file" "$1" "$2" | sed -n 2p)
		if [ "$got" = "$3" ]; then
			report ok "$description: pixel $1,$2"
		else
			report bad "$description: pixel $1,$2" "got $got, wanted $3"
		fi
		shift 3
	done
}

# Usage: expect_png_pixel_not file description x y rgb...
expect_png_pixel_not() {
	got=$("$png_probe" "$1" "$3" "$4" | sed -n 2p)
	shift 4
	for unwanted in "$@"; do
		if [ "$got" = "$unwanted" ]; then
			report bad "$description" "got $got"
			return 0
		fi
	done
	report ok "$description"
}

# Usage: expect_shot file description x y rgb
expect_shot() {
	got=$(read_pixel "$1" "$3" "$4")
	if [ "$got" = "$5" ]; then
		report ok "$2"
	else
		report bad "$2" "got $got, wanted $5"
	fi
}

# Usage: expect_file_has file description pattern
expect_file_has() {
	if grep -q -- "$3" "$1" 2>/dev/null; then
		report ok "$2"
	else
		report bad "$2" "no \"$3\" in $1"
	fi
}

case_main() {
	rig_limit_seconds=$rig_limit_seconds_main
	run_screenshot_case main true main_actions "$main_settle_seconds"
	expect_file_has "$CHECK_DIR/actions-done" "every step ran inside the rig" finished
	expect_log_lines "each open captures the one output" 'screenshot: captured 1 output(s)$' 7
	expect_log_lines "seven pictures are saved" 'screenshot: saved ' 6
	expect_png "$CHECK_DIR/region.png" "a 100x100 region drag" 100x100 \
		10 50 "$left_rgb" 90 50 "$right_rgb"
	opened=$(read_pixel "$CHECK_DIR/opened.ppm" "$low_left_x" "$low_left_y")
	if [ "$opened" != "$left_rgb" ]; then
		report ok "the open overlay dims the frozen screen"
	else
		report bad "the open overlay dims the frozen screen" "got $opened"
	fi
	expect_shot "$CHECK_DIR/selected.ppm" "the dragged region shows clear" 620 350 "$left_rgb"
	expect_shot "$CHECK_DIR/frozen.ppm" "the overlay stays frozen when the screen changes" \
		"$low_left_x" "$low_left_y" "$opened"
	expect_png "$CHECK_DIR/frozen.png" "the saved region is the frozen one" 200x100 \
		10 10 "$left_rgb" 190 90 "$left_rgb"
	expect_shot "$CHECK_DIR/unfrozen.ppm" "the changed screen shows after saving" \
		"$low_left_x" "$low_left_y" "$changed_rgb"
	expect_png "$CHECK_DIR/output.png" "an output click saves the whole output" 1280x720 \
		"$low_left_x" "$low_left_y" "$left_rgb" 1200 "$low_left_y" "$right_rgb"
	expect_png "$CHECK_DIR/window.png" "a window click saves the floating window" 200x150 \
		100 75 "$left_rgb"
	expect_png "$CHECK_DIR/annotated.png" "marks are saved" 300x300 \
		20 60 "$primary_rgb" 60 60 "$left_rgb" 250 250 "$right_rgb" 101 151 "$left_rgb"
	description="a redaction mixes the block over the middle line"
	expect_png_pixel_not "$CHECK_DIR/annotated.png" "$description" 140 200 "$left_rgb" "$right_rgb"
	expect_log_lines "Escape logs cancelled" 'screenshot: cancelled$' 1
	expect_empty "$CHECK_DIR/after-escape.txt" "Escape saves nothing"
	expect_shot "$CHECK_DIR/escaped.ppm" "Escape removes the overlay" "$low_left_x" "$low_left_y" "$left_rgb"
	expect_file_has "$CHECK_DIR/now-reply.txt" "--now replies with the saved path" "$CHECK_DIR/shots/.*\.png"
	expect_png "$CHECK_DIR/now.png" "--now saves the output" 1280x720 "$low_left_x" "$low_left_y" "$left_rgb"
	if cmp -s "$CHECK_DIR/pasted.png" "$CHECK_DIR/now.png"; then
		report ok "the picture is on the clipboard as image/png"
	else
		report bad "the picture is on the clipboard as image/png" "wl-paste gave other bytes"
	fi
	expect_log_lines "copies are logged" 'screenshot: copied$' 6
	expect_file_has "$CHECK_DIR/notifications.txt" "a notification announces it" 'Screenshot saved'
	expect_empty "$CHECK_DIR/reply-window.txt" "window mode opens with Mango geometry (ok prints nothing)"
	expect_log_lines "window mode found both windows" 'screenshot: open window (2 windows)$' 1
	expect_log_lines "no step failed" 'screenshot: failed' 0
	expect_log_lines "nothing leaked" 'leak' 0
}

# Usage: expect_empty file description
expect_empty() {
	if [ -e "$1" ] && [ ! -s "$1" ]; then
		report ok "$2"
	else
		report bad "$2" "$1 is missing or not empty"
	fi
}

case_disabled() {
	run_screenshot_case disabled false disabled_actions "$short_settle_seconds"
	expect_file_has "$CHECK_DIR/reply-region.txt" "region replies disabled" '^disabled$'
	expect_file_has "$CHECK_DIR/now-reply.txt" "--now replies disabled" '^disabled$'
	expect_log_lines "enabled = false captures nothing" 'screenshot: ' 0
}

if [ "${1:-}" = --session ]; then
	screenshot_session
	exit 0
fi

# The fake Mango: one 1280x720 monitor on tag 1 with a tiled window over
# it and a floating 200x150 window at 100,100 on top.
monitors_json='{"monitors":[{"name":"HEADLESS-1","active":true,"layout_symbol":"T","x":0,"y":0,"width":1280,"height":720,"active_client":{"id":21,"title":"term","appid":"foot"}}]}'
tags_json='{"all_tags":[{"monitor":"HEADLESS-1","tags":[{"index":1,"is_active":true,"is_urgent":false,"client_count":2}],"active_tags":[1]}]}'
clients_json='{"clients":[{"id":21,"title":"term","appid":"foot","monitor":"HEADLESS-1","tags":[1],"x":0,"y":0,"width":1280,"height":720},{"id":22,"title":"chat","appid":"chat","monitor":"HEADLESS-1","tags":[1],"is_floating":true,"x":100,"y":100,"width":200,"height":150}]}'

begin_check screenshot
for needed in "$virtual_pointer_binary" "$fake_mango_binary" "$make_image" "$png_probe"; do
	[ -x "$needed" ] || {
		echo "FAIL: build $needed first (zig build virtual-pointer fake-mango make-test-image png-probe)"
		exit 1
	}
done
for tool in wtype wl-paste grim; do
	command -v "$tool" >/dev/null 2>&1 || {
		echo "SKIP: $tool is not installed"
		exit 0
	}
done

case_main
case_disabled

[ "$failures" -eq 0 ]
