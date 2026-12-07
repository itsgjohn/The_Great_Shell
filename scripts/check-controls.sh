#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the control centre. One private bus stands in for the
# system and the session bus with the fakes on it (NetworkManager, BlueZ,
# logind with a fake backlight folder, an MPRIS player), next to a private
# PipeWire; clicks come from the virtual pointer, keys from wtype.
#
# Cases, one daemon run each:
#   toggles       each quick toggle reaches its backend (log, fake, Wayland
#                 request); `sections = toggles` opens only what it needs
#   levels        volume slider, mute and brightness slider reach PipeWire
#                 and logind; no system bus is opened
#   connections   the Wi-Fi row folds its list open, a saved network is
#                 joined; the Bluetooth row lists devices and connects one
#   media         play-pause reaches the player; no player hides the section
#   notifications rows show, a click drops one, Clear all empties the history
#   order         the config's section order is the drawn order, and a
#                 reload changes it; Escape and a click away close
#   disabled      `enabled = false` replies `disabled` and draws nothing
set -eu

output_width=1280
output_height=720
start_wait_seconds=3
step_seconds=1
fake_start_seconds=1
settle_long_seconds=30
settle_short_seconds=14
# wtype makes a new virtual keyboard each run; the shell binds it first.
wtype_wait_ms=300
# The panel is 380 wide, 8 px from the right edge, and starts below the bar.
panel_left=892
panel_top=44
# A pixel of the card's own colour, inside the panel's padding.
card_rgb='38 36 45'
backlight_name=fake0
backlight_max=255
backlight_start=128
# 65 % of 255, rounded.
raw_for_65=166

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
fake_network_binary=$script_dir/../zig-out/bin/fake-network-manager
fake_bluez_binary=$script_dir/../zig-out/bin/fake-bluez
fake_logind_binary=$script_dir/../zig-out/bin/fake-logind
fake_mpris_binary=$script_dir/../zig-out/bin/fake-mpris-player
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"
# shellcheck source=scripts/popouts/audio.sh
. "$script_dir/popouts/audio.sh"
# The rig's limit must outlast the longest settle time (check-common.sh sets
# its own, so this comes after it).
rig_limit_seconds=60

# Usage: shoot name
# With CHECK_KEEP=folder (a debugging aid) each shot is also kept there as PNG.
shoot() {
	env -u WAYLAND_DEBUG grim -t ppm "$CHECK_DIR/$1.ppm"
	[ -z "${CHECK_KEEP:-}" ] || env -u WAYLAND_DEBUG grim -t png "$CHECK_KEEP/$(basename "$CHECK_DIR")-$1.png"
}

# Usage: shell_command args...  (the client's reply goes to stdout)
shell_command() {
	"$shell_binary" "$@" 2>/dev/null || true
}

# Usage: type_keys wtype-args...
type_keys() {
	env -u WAYLAND_DEBUG wtype -s "$wtype_wait_ms" "$@"
	sleep "$step_seconds"
}

# Usage: click x y  (panel-local coordinates)
click() {
	env -u WAYLAND_DEBUG "$virtual_pointer_binary" "$((panel_left + $1))" "$((panel_top + $2))" \
		"$output_width" "$output_height" >/dev/null 2>&1 || true
	sleep "$step_seconds"
}

# Usage: click_screen x y  (output coordinates)
click_screen() {
	env -u WAYLAND_DEBUG "$virtual_pointer_binary" "$1" "$2" "$output_width" "$output_height" >/dev/null 2>&1 || true
	sleep "$step_seconds"
}

# Usage: start_helper name binary args...
# Starts a helper reading lines from the fifo $CHECK_DIR/name.in.
start_helper() {
	helper_name=$1
	helper_binary=$2
	shift 2
	mkfifo "$CHECK_DIR/$helper_name.in"
	"$helper_binary" "$@" <>"$CHECK_DIR/$helper_name.in" >"$CHECK_DIR/$helper_name.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
}

# Usage: notify args...  (notify-send on the private session bus)
notify() {
	env -u WAYLAND_DEBUG notify-send "$@" >/dev/null 2>&1 || true
}

# Usage: expect_pixel_in file description x y rgb  (panel-local x y)
expect_pixel_in() {
	got=$(read_pixel "$1" "$((panel_left + $3))" "$((panel_top + $4))")
	if [ "$got" = "$5" ]; then
		report ok "$2"
	else
		report bad "$2" "got $got, wanted $5"
	fi
}

# Usage: expect_other_pixel_in file description x y rgb  (panel-local x y)
expect_other_pixel_in() {
	got=$(read_pixel "$1" "$((panel_left + $3))" "$((panel_top + $4))")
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
		report bad "$2" "no \"$3\" in $1: $(tr '\n' ' ' <"$1" 2>/dev/null | cut -c1-120)"
	fi
}

# Usage: expect_line_count file description count
expect_line_count() {
	found=$(wc -l <"$1" 2>/dev/null || echo missing)
	if [ "$found" = "$3" ]; then
		report ok "$2"
	else
		report bad "$2" "$found lines in $1, wanted $3"
	fi
}

# Usage: pixel_of file x y  (panel-local x y)
pixel_of() {
	read_pixel "$1" "$((panel_left + $2))" "$((panel_top + $3))"
}

# Runs inside the rig: one private bus as the system and the session bus,
# the fakes the case asks for, PipeWire, then the case's actions next to the
# daemon.
controls_session() {
	begin_session
	start_private_bus "$CHECK_DIR/bus-address"
	DBUS_SYSTEM_BUS_ADDRESS=$private_bus_address
	DBUS_SESSION_BUS_ADDRESS=$private_bus_address
	PIPEWIRE_RUNTIME_DIR=$CHECK_DIR/pipewire-run
	mkdir -p "$PIPEWIRE_RUNTIME_DIR" "$CHECK_DIR/backlight/$backlight_name"
	chmod 700 "$PIPEWIRE_RUNTIME_DIR"
	export DBUS_SYSTEM_BUS_ADDRESS DBUS_SESSION_BUS_ADDRESS PIPEWIRE_RUNTIME_DIR
	echo "$backlight_max" >"$CHECK_DIR/backlight/$backlight_name/max_brightness"
	echo "$backlight_start" >"$CHECK_DIR/backlight/$backlight_name/brightness"
	"$fake_logind_binary" "$CHECK_DIR/backlight" >"$CHECK_DIR/logind.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	[ "${CHECK_AUDIO:-}" = yes ] && start_sound_server
	[ "${CHECK_NETWORK:-}" = yes ] && start_helper network "$fake_network_binary" wifi 90
	if [ "${CHECK_BLUEZ:-}" = yes ]; then
		start_helper bluez "$fake_bluez_binary" on
		printf 'add 1\nadd 2\n' >"$CHECK_DIR/bluez.in"
	fi
	[ "${CHECK_MPRIS:-}" = yes ] && start_helper music "$fake_mpris_binary"
	sleep "$fake_start_seconds"
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	# Every Wayland request goes to the daemon's log, to see the idle
	# inhibitor being made and destroyed.
	WAYLAND_DEBUG=client
	export WAYLAND_DEBUG
	daemon_session
}

# The config of a case, with the sections and toggles it lists.
# Usage: config_for sections toggles
config_for() {
	printf '[theme]\nicon_font = Material Icons\n[osd]\nbacklight_dir = %s/backlight\n[notifications]\nenabled = true\ncorner = bottom_left\n[power]\nenabled = true\n[controls]\nenabled = true\nsections = %s\ntoggles = %s\n' \
		"$CHECK_DIR" "$1" "$2"
}

# Usage: run_controls_case name config actions settle_seconds flags...
# The flags (audio network bluez mpris) say which fakes to start.
run_controls_case() {
	case_name=$1
	CHECK_DIR=$work_dir/$case_name-extra
	mkdir -p "$CHECK_DIR"
	CHECK_ACTIONS=$3
	settle_seconds=$4
	shift 4
	CHECK_AUDIO=no CHECK_NETWORK=no CHECK_BLUEZ=no CHECK_MPRIS=no
	for flag in "$@"; do
		case $flag in
		audio) CHECK_AUDIO=yes ;;
		network) CHECK_NETWORK=yes ;;
		bluez) CHECK_BLUEZ=yes ;;
		mpris) CHECK_MPRIS=yes ;;
		esac
	done
	export CHECK_DIR CHECK_ACTIONS CHECK_AUDIO CHECK_NETWORK CHECK_BLUEZ CHECK_MPRIS
	config=$(CHECK_DIR=$CHECK_DIR config_for "$CASE_SECTIONS" "$CASE_TOGGLES")
	[ -n "${CASE_CONFIG:-}" ] && config=$CASE_CONFIG
	run_case "$case_name" "$config" ''
	[ -z "${CHECK_KEEP:-}" ] || grep -v '^\[' "$log" | cut -c1-200 >"$CHECK_KEEP/$case_name-daemon.log" || true
}

# shellcheck source=scripts/controls/toggles.sh
. "$script_dir/controls/toggles.sh"
# shellcheck source=scripts/controls/levels.sh
. "$script_dir/controls/levels.sh"
# shellcheck source=scripts/controls/connections.sh
. "$script_dir/controls/connections.sh"
# shellcheck source=scripts/controls/media.sh
. "$script_dir/controls/media.sh"
# shellcheck source=scripts/controls/notifications.sh
. "$script_dir/controls/notifications.sh"
# shellcheck source=scripts/controls/order.sh
. "$script_dir/controls/order.sh"
# shellcheck source=scripts/controls/disabled.sh
. "$script_dir/controls/disabled.sh"

if [ "${1:-}" = --session ]; then
	controls_session
	exit 0
fi

begin_check controls
for needed in "$fake_network_binary" "$fake_bluez_binary" "$fake_logind_binary" "$fake_mpris_binary" "$virtual_pointer_binary"; do
	[ -x "$needed" ] || {
		echo "FAIL: build $needed first (zig build fake-network-manager fake-bluez fake-logind fake-mpris-player virtual-pointer)"
		exit 1
	}
done
for tool in dbus-daemon pipewire wireplumber wtype notify-send grim; do
	command -v "$tool" >/dev/null 2>&1 || {
		echo "SKIP: $tool is not installed"
		exit 0
	}
done

# CHECK_ONLY names the cases to run, such as `CHECK_ONLY="levels media"`.
for case_name_to_run in ${CHECK_ONLY:-toggles levels connections media notifications order disabled}; do
	"case_$case_name_to_run"
done

[ "$failures" -eq 0 ]
