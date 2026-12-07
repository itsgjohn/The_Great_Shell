#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the bar popouts. A private bus stands in for the system
# bus with the fake services on it, and one virtual pointer, driven line by
# line, hovers and clicks.
# Battery: hovering the module opens its card under the bar and leaving
# closes it; a click pins it open after the pointer leaves and a second
# click closes it; the card's close spot closes a pinned card; with
# `[bar] popouts = false` hovering opens nothing.
#
# Audio: a private PipeWire with two null sinks and WirePlumber; clicking the
# slider sets the volume, scrolling steps it, the mute row mutes and a click
# on the other output makes it the default (checked with wpctl).
#
# Network: a fake NetworkManager with wifi; the card lists three access
# points (the third appears while the card is open), clicking a saved one
# asks NetworkManager to join it, a click on an unsaved one only logs, and
# the switch turns the radio off and on again.
#
# Bluetooth: a fake BlueZ with two paired devices; the card lists them, a
# click on the first connects it and a second click disconnects it, and the
# power switch turns the adapter off and on again.
#
# Music: a fake MPRIS player on a private session bus; the module shows its
# track, the card's play-pause button reaches the player, and a new track
# (with a PNG cover) shows on the card.
#
# Adding a popout case: write a `<name>_pointer_actions` function (pointer
# commands and screenshots into $CHECK_DIR), a `case_<name>` that calls
# run_popout_case with a config and the fakes it needs, then the
# expectations; call it at the bottom.
set -eu

battery_config='[theme]
icon_font = Material Icons
[bar]
right = battery, clock'
battery_off_config="$battery_config
popouts = false"
output_width=1280
output_height=720
# The fake battery is full, as the test font "Material Icons" has the
# battery_full icon but not the battery_N_bar levels (a missing icon still
# takes room, which would move the module and the card).
# On the battery module (icon and percent) in the right pill, and far away
# from the bar on the empty desktop.
battery_x=1180
battery_y=18
away_x=640
away_y=400
# Inside the card's left padding, below the bar: the card is pushed against
# the right edge, from x 1014 (1280 - 260 wide - 6 margin) and y 42.
card_x=1020
card_y=150
card_rgb='38 36 45'
# The middle of the card's close spot, at the right end of its header row.
close_x=1246
close_y=72
# Seconds the session waits for each step: longer than the open delay and
# the close grace together.
start_wait_seconds=3
step_seconds=1
fake_start_seconds=1
long_settle_seconds=16
short_settle_seconds=8

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
fake_upower_binary=$script_dir/../zig-out/bin/fake-upower
fake_network_binary=$script_dir/../zig-out/bin/fake-network-manager
fake_bluez_binary=$script_dir/../zig-out/bin/fake-bluez
fake_mpris_binary=$script_dir/../zig-out/bin/fake-mpris-player
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"
# shellcheck source=scripts/popouts/audio.sh
. "$script_dir/popouts/audio.sh"
# shellcheck source=scripts/popouts/network.sh
. "$script_dir/popouts/network.sh"
# shellcheck source=scripts/popouts/bluetooth.sh
. "$script_dir/popouts/bluetooth.sh"
# shellcheck source=scripts/popouts/music.sh
. "$script_dir/popouts/music.sh"

# Usage: start_helper name binary args...
# Starts a helper reading lines from the fifo $CHECK_DIR/name.in.
start_helper() {
	helper_name=$1
	helper_binary=$2
	shift 2
	mkfifo "$CHECK_DIR/$helper_name.in"
	# Read-write open, so starting does not wait for a writer.
	"$helper_binary" "$@" <>"$CHECK_DIR/$helper_name.in" >"$CHECK_DIR/$helper_name.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
}

# Usage: point command...
# Sends one command to the virtual pointer.
point() {
	echo "$*" >"$CHECK_DIR/pointer.in"
}

# Usage: shoot name
shoot() {
	grim -t ppm "$CHECK_DIR/$1.ppm"
}

# Runs inside the rig: the private bus, the fakes the case asks for, the
# pointer, then the case's pointer actions next to the daemon.
popout_session() {
	begin_session
	start_private_bus "$CHECK_DIR/bus-address"
	DBUS_SYSTEM_BUS_ADDRESS=$private_bus_address
	export DBUS_SYSTEM_BUS_ADDRESS
	# An empty folder of its own, so no other PipeWire is ever found.
	PIPEWIRE_RUNTIME_DIR=$CHECK_DIR/pipewire-run
	mkdir -p "$PIPEWIRE_RUNTIME_DIR"
	chmod 700 "$PIPEWIRE_RUNTIME_DIR"
	export PIPEWIRE_RUNTIME_DIR
	if [ "${CHECK_AUDIO:-}" = yes ]; then
		start_sound_server
	fi
	if [ "${CHECK_UPOWER:-}" = yes ]; then
		start_helper upower "$fake_upower_binary" 100 discharging
	fi
	if [ "${CHECK_NETWORK:-}" = yes ]; then
		start_helper network "$fake_network_binary" wifi 90
	fi
	if [ "${CHECK_BLUEZ:-}" = yes ]; then
		start_helper bluez "$fake_bluez_binary" on
		printf 'add 1\nadd 2\n' >"$CHECK_DIR/bluez.in"
	fi
	if [ "${CHECK_MPRIS:-}" = yes ]; then
		DBUS_SESSION_BUS_ADDRESS=$private_bus_address
		export DBUS_SESSION_BUS_ADDRESS
		write_test_cover "$CHECK_DIR/cover.png"
		start_helper music "$fake_mpris_binary"
	fi
	sleep "$fake_start_seconds"
	start_helper pointer "$virtual_pointer_binary" --stdin "$output_width" "$output_height"
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

# Hover, leave, pin, leave, unpin, pin again and close with the close spot.
battery_pointer_actions() {
	sleep "$start_wait_seconds"
	point move "$battery_x" "$battery_y"
	sleep "$step_seconds"
	shoot hover
	point move "$away_x" "$away_y"
	sleep "$step_seconds"
	shoot away
	point move "$battery_x" "$battery_y"
	sleep "$step_seconds"
	point click
	point move "$away_x" "$away_y"
	sleep "$step_seconds"
	shoot pinned
	point move "$battery_x" "$battery_y"
	point click
	sleep "$step_seconds"
	shoot unpinned
	point click
	sleep "$step_seconds"
	point move "$close_x" "$close_y"
	point click
	sleep "$step_seconds"
	shoot closed
}

# Only hovers, for the case with popouts turned off.
hover_pointer_actions() {
	sleep "$start_wait_seconds"
	point move "$battery_x" "$battery_y"
	sleep "$step_seconds"
	shoot hover
}

# Usage: run_popout_case name config actions upower [audio [network [bluez [mpris]]]]
run_popout_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	CHECK_ACTIONS=$3
	CHECK_UPOWER=$4
	CHECK_AUDIO=${5:-no}
	CHECK_NETWORK=${6:-no}
	CHECK_BLUEZ=${7:-no}
	CHECK_MPRIS=${8:-no}
	export CHECK_DIR CHECK_ACTIONS CHECK_UPOWER CHECK_AUDIO CHECK_NETWORK CHECK_BLUEZ CHECK_MPRIS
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

case_battery() {
	settle_seconds=$long_settle_seconds
	run_popout_case battery "$battery_config" battery_pointer_actions yes
	expect_pixel_in "$CHECK_DIR/hover.ppm" "hovering the battery opens its card" "$card_x" "$card_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/away.ppm" "leaving closes the card" "$card_x" "$card_y" "$card_rgb"
	expect_pixel_in "$CHECK_DIR/pinned.ppm" "a clicked card stays after leaving" "$card_x" "$card_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/unpinned.ppm" "a second click closes it" "$card_x" "$card_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/closed.ppm" "the close spot closes a pinned card" "$card_x" "$card_y" "$card_rgb"
	expect_log_lines "each opening is logged" 'popout: open battery$' 3
	expect_log_lines "each closing is logged" 'popout: closed battery$' 3
}

# Usage: expect_file_has file description pattern
expect_file_has() {
	if grep -q -- "$3" "$1" 2>/dev/null; then
		report ok "$2"
	else
		report bad "$2" "no \"$3\" in $1: $(tr '\n' ' ' <"$1" 2>/dev/null | cut -c1-120)"
	fi
}

case_battery_off() {
	settle_seconds=$short_settle_seconds
	run_popout_case batteryoff "$battery_off_config" hover_pointer_actions yes
	expect_other_pixel_in "$CHECK_DIR/hover.ppm" "with popouts off hovering opens no card" "$card_x" "$card_y" "$card_rgb"
	expect_log_lines "with popouts off nothing is logged" 'popout:' 0
}

if [ "${1:-}" = --session ]; then
	popout_session
	exit 0
fi

begin_check popouts
for needed in "$fake_upower_binary" "$virtual_pointer_binary"; do
	[ -x "$needed" ] || {
		echo "FAIL: build $needed first (zig build fake-upower virtual-pointer)"
		exit 1
	}
done
command -v dbus-daemon >/dev/null 2>&1 || {
	echo "SKIP: dbus-daemon is not installed"
	exit 0
}

case_battery
if command -v pipewire >/dev/null 2>&1 && command -v wireplumber >/dev/null 2>&1; then
	case_audio
else
	echo "SKIP: pipewire or wireplumber is not installed"
fi
if [ -x "$fake_network_binary" ]; then
	case_network
else
	echo "FAIL: build $fake_network_binary first (zig build fake-network-manager)"
	failures=$((failures + 1))
fi
if [ -x "$fake_bluez_binary" ]; then
	case_bluetooth
else
	echo "FAIL: build $fake_bluez_binary first (zig build fake-bluez)"
	failures=$((failures + 1))
fi
if [ -x "$fake_mpris_binary" ]; then
	case_music
else
	echo "FAIL: build $fake_mpris_binary first (zig build fake-mpris-player)"
	failures=$((failures + 1))
fi
case_battery_off

[ "$failures" -eq 0 ]
