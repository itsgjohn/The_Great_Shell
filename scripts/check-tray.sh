#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the system tray: no D-Bus by default, an item's icon drawn
# in the bar, a click reaching the item, the icon vanishing when the item dies,
# and a missing session bus giving one warning with the bar still drawn.
set -eu

# Theme colours as "r g b" (src/theme.zig defaults, no config overrides).
surface_rgb='23 22 29'
item_hex='#ff0000'
item_rgb='255 0 0'
# Centre of the first tray icon in the right pill of a 1280 px output (Stage 4
# Notes in the plan); once the item is gone the pill shrinks and this spot is
# bare surface.
icon_x=1208
icon_y=17
# A spot inside the right pill (rows 5..31, ends at x 1274) away from any text.
pill_rgb='38 36 45'
pill_x=1260
pill_y=8

tray_config='[bar]
right = tray, clock'
output_width=1280
output_height=720
# Seconds the session waits for each step: the shell and item to start, a
# click to be handled, the tray to drop a killed item.
start_wait_seconds=3
click_wait_seconds=2
removal_wait_seconds=2
# Rig settle time for the long cases: the waits above plus the click tool's own.
tray_settle_seconds=14
default_settle_seconds=3
missing_socket=/nonexistent/ryoku-no-bus

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
fake_item_binary=$script_dir/../zig-out/bin/fake-tray-item
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# Runs inside the rig. Starts the bus and item as the case asks, takes a
# screenshot before and after the click and after the item is killed.
tray_session() {
	begin_session
	case ${CHECK_BUS:-} in
	private)
		start_private_bus "$CHECK_DIR/bus-address"
		DBUS_SESSION_BUS_ADDRESS=$private_bus_address
		export DBUS_SESSION_BUS_ADDRESS
		;;
	missing) DBUS_SESSION_BUS_ADDRESS=unix:path=$missing_socket && export DBUS_SESSION_BUS_ADDRESS ;;
	esac
	if [ "${CHECK_ITEM:-}" = yes ]; then
		"$fake_item_binary" "$item_hex" >"$CHECK_DIR/item.log" 2>&1 &
		item_pid=$!
		session_extra_pids=$item_pid
	fi
	if [ "${CHECK_ITEM:-}" = yes ]; then
		tray_actions &
		session_helper_pid=$!
	fi
	daemon_session
}

# Background part of the session: screenshots around a click and a kill.
tray_actions() {
	sleep "$start_wait_seconds"
	grim -t ppm "$CHECK_DIR/before.ppm"
	"$virtual_pointer_binary" "$icon_x" "$icon_y" "$output_width" "$output_height" \
		>"$CHECK_DIR/click.log" 2>&1 || true
	sleep "$click_wait_seconds"
	kill "$item_pid" 2>/dev/null || true
	sleep "$removal_wait_seconds"
	grim -t ppm "$CHECK_DIR/after.ppm"
}

# Usage: run_tray_case name config bus item
run_tray_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	CHECK_BUS=$3
	CHECK_ITEM=$4
	export CHECK_DIR CHECK_BUS CHECK_ITEM
	run_case "$1" "$2" ''
}

case_default() {
	settle_seconds=$default_settle_seconds
	run_tray_case default '' private no
	expect_log_lines "the default config logs no tray lines" '^.*\(tray:\|dbus:\)' 0
}

case_item() {
	settle_seconds=$tray_settle_seconds
	run_tray_case item "$tray_config" private yes
	expect_log_lines "the tray reports one item" 'tray: 1 item(s)' 1
	got=$(read_pixel "$CHECK_DIR/before.ppm" "$icon_x" "$icon_y")
	if [ "$got" = "$item_rgb" ]; then
		report ok "the item's icon is drawn in the bar"
	else
		report bad "the item's icon is drawn in the bar" "got $got, wanted $item_rgb"
	fi
	if grep -q '^Activate' "$CHECK_DIR/item.log"; then
		report ok "a click on the icon makes the item receive Activate"
	else
		report bad "a click on the icon makes the item receive Activate" "item log: $(tr '\n' ' ' <"$CHECK_DIR/item.log" | cut -c 1-120)"
	fi
	got=$(read_pixel "$CHECK_DIR/after.ppm" "$icon_x" "$icon_y")
	if [ "$got" = "$surface_rgb" ]; then
		report ok "the icon is gone after the item is killed"
	else
		report bad "the icon is gone after the item is killed" "got $got, wanted $surface_rgb"
	fi
	expect_log_lines "the tray reports no items after the kill" 'tray: 0 item(s)' 1
}

case_no_bus() {
	settle_seconds=$default_settle_seconds
	run_tray_case nobus "$tray_config" missing no
	expect_log_lines "a missing bus gives one warning" 'tray: no session bus' 1
	expect_pixel "the bar is still drawn" "$pill_x" "$pill_y" "$pill_rgb"
}

if [ "${1:-}" = --session ]; then
	tray_session
	exit 0
fi

begin_check tray
for needed in "$fake_item_binary" "$virtual_pointer_binary"; do
	[ -x "$needed" ] || {
		echo "FAIL: build $needed first (zig build fake-tray-item virtual-pointer)"
		exit 1
	}
done
command -v dbus-daemon >/dev/null 2>&1 || {
	echo "SKIP: dbus-daemon is not installed"
	exit 0
}

case_default
case_item
case_no_bus

[ "$failures" -eq 0 ]
