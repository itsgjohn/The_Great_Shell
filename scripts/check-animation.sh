#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of animation, using the battery popout. A private bus
# stands in for the system bus with the fake UPower on it, and a virtual
# pointer, driven line by line, hovers the battery module.
#
# Off (the default): the card opens and closes as before, no `anim:` start
# or idle lines appear and the shell asks for no animation frames.
# On: opening logs `anim: start popout open` and `anim: idle popout` within
# the duration plus a margin, closing logs a start and idle pair before the
# card goes, and the open card is pixel for pixel the card drawn without
# animation.
# Slow (`duration_scale = 4`): a screenshot right after the open shows the card only
# partly unrolled (its bottom still shows the desktop); later it is whole.
# Motion (scripts/animation/motion.sh): the tag mark slides after a switch
# and a hovered module or list row lights up, with the same end pixels as
# without animation.
set -eu

battery_config='[theme]
icon_font = Material Icons
[bar]
right = battery, clock'
on_config="$battery_config
[animation]
enabled = true"
slow_config="$on_config
duration_scale = 4"
output_width=1280
output_height=720
# On the battery module, and far from the bar on the empty desktop.
battery_x=1180
battery_y=18
away_x=640
away_y=400
# The battery card: pushed against the right edge, 260 by 178 pixels, 6
# under a 36 pixel bar.
card_left=1014
card_top=42
card_width=260
card_height=178
card_rgb='38 36 45'
# Inside the card's bottom padding, in the middle, and inside its top
# padding above that.
card_bottom_x=1144
card_bottom_y=214
card_top_y=46
# Longest wait from open to idle: the 180 ms reveal (150 ms hide) plus a
# margin for the configure round trip and the frame clock.
open_limit_ms=330
close_limit_ms=300
# Seconds each step waits: longer than the open delay plus the animation.
start_wait_seconds=3
step_seconds=1
slow_step_seconds=2
fake_start_seconds=1
case_settle_seconds=10
# Polls of the daemon log while waiting for the card to open.
open_poll_seconds=0.02
open_poll_tries=100
# Wait after the open before the mid-way shot: well inside the slow 720 ms
# reveal, past its first slow frames.
early_shot_delay_seconds=0.2

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
fake_upower_binary=$script_dir/../zig-out/bin/fake-upower
fake_mango_binary=$script_dir/../zig-out/bin/fake-mango
fake_network_binary=$script_dir/../zig-out/bin/fake-network-manager
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"
# shellcheck source=scripts/animation/motion.sh
. "$script_dir/animation/motion.sh"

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
point() {
	echo "$*" >"$CHECK_DIR/pointer.in"
}

# Usage: shoot name
shoot() {
	grim -t ppm "$CHECK_DIR/$1.ppm"
}

# Asks the daemon to quit, so it writes its exit log line.
quit_daemon() {
	"$shell_binary" quit >/dev/null 2>&1 || true
}

# Runs inside the rig: the private bus, the fake UPower, the pointer, then
# the case's pointer actions next to the daemon.
animation_session() {
	begin_session
	start_private_bus "$CHECK_DIR/bus-address"
	DBUS_SYSTEM_BUS_ADDRESS=$private_bus_address
	export DBUS_SYSTEM_BUS_ADDRESS
	start_helper upower "$fake_upower_binary" 100 discharging
	if [ "${CHECK_NETWORK:-no}" = yes ]; then
		start_helper network "$fake_network_binary" wifi 90
	fi
	unset MANGO_INSTANCE_SIGNATURE
	if [ "${CHECK_MANGO:-no}" = yes ]; then
		start_fake_mango
	fi
	sleep "$fake_start_seconds"
	start_helper pointer "$virtual_pointer_binary" --stdin "$output_width" "$output_height"
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

# Hover until the card is whole, then leave until it is gone.
open_close_actions() {
	sleep "$start_wait_seconds"
	point move "$battery_x" "$battery_y"
	sleep "$step_seconds"
	shoot open
	point move "$away_x" "$away_y"
	sleep "$step_seconds"
	shoot away
	quit_daemon
}

# Hover, shoot shortly after the card opens, and again once it is whole.
slow_actions() {
	sleep "$start_wait_seconds"
	point move "$battery_x" "$battery_y"
	tries=0
	while ! grep -q 'popout: open battery' "$CHECK_LOG" && [ "$tries" -lt "$open_poll_tries" ]; do
		sleep "$open_poll_seconds"
		tries=$((tries + 1))
	done
	sleep "$early_shot_delay_seconds"
	shoot early
	sleep "$slow_step_seconds"
	shoot whole
	quit_daemon
}

# Usage: run_animation_case name config actions
run_animation_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	run_animation_case_in "$@"
}

# Like run_animation_case, in a CHECK_DIR the caller has already made.
run_animation_case_in() {
	CHECK_ACTIONS=$3
	export CHECK_DIR CHECK_ACTIONS CHECK_MANGO CHECK_NETWORK
	settle_seconds=$case_settle_seconds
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

# Usage: card_checksum file
# Prints a checksum of the card's rows in a binary PPM screenshot.
card_checksum() {
	header=$(head -n "$ppm_header_lines" "$1")
	header_bytes=$(($(printf '%s' "$header" | wc -c) + 1))
	row=$card_top
	last_row=$((card_top + card_height))
	while [ "$row" -lt "$last_row" ]; do
		offset=$((header_bytes + (row * output_width + card_left) * bytes_per_pixel))
		tail -c +"$((offset + 1))" "$1" | head -c "$((card_width * bytes_per_pixel))"
		row=$((row + 1))
	done | cksum
}

# Usage: expect_idle_within description nth limit_ms
# Checks the nth `anim: idle popout after <n> ms` line is within the limit.
expect_idle_within() {
	took=$(grep 'anim: idle popout after' "$log" | sed -n "$2p" | sed 's/.* after \([0-9]*\) ms.*/\1/')
	if [ -n "$took" ] && [ "$took" -le "$3" ]; then
		report ok "$1 ($took ms)"
	else
		report bad "$1" "took '${took}' ms, limit $3"
	fi
}

# Usage: expect_in_order description first_pattern second_pattern
expect_in_order() {
	first=$(grep -n -m 1 "$2" "$log" | cut -d: -f1)
	second=$(grep -n -m 1 "$3" "$log" | cut -d: -f1)
	if [ -n "$first" ] && [ -n "$second" ] && [ "$first" -lt "$second" ]; then
		report ok "$1"
	else
		report bad "$1" "lines '${first}' and '${second}'"
	fi
}

case_off() {
	run_animation_case off "$battery_config" open_close_actions
	off_shot=$CHECK_DIR/open.ppm
	expect_pixel_in "$off_shot" "without animation the card opens" "$card_bottom_x" "$card_bottom_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/away.ppm" "without animation the card closes" "$card_bottom_x" "$card_bottom_y" "$card_rgb"
	expect_log_lines "without animation nothing starts" 'anim: start' 0
	expect_log_lines "without animation nothing goes idle" 'anim: idle' 0
	expect_log_lines "without animation no frames are asked for" 'anim: 0 frames$' 1
	off_checksum=$(card_checksum "$off_shot")
}

case_on() {
	run_animation_case on "$on_config" open_close_actions
	expect_in_order "opening starts then ends a tween" 'anim: start popout open$' 'anim: idle popout'
	expect_idle_within "the reveal ends in time" 1 "$open_limit_ms"
	expect_log_lines "closing starts a tween" 'anim: start popout close$' 1
	expect_idle_within "the hide ends in time" 2 "$close_limit_ms"
	expect_in_order "the card goes after its hide" 'anim: idle popout after' 'popout: closed battery$'
	expect_other_pixel_in "$CHECK_DIR/away.ppm" "with animation the card closes" "$card_bottom_x" "$card_bottom_y" "$card_rgb"
	if grep -q 'anim: [1-9][0-9]* frames$' "$log"; then
		report ok "the shell drew animation frames"
	else
		report bad "the shell drew animation frames" "no 'anim: <n> frames' line above 0"
	fi
	on_checksum=$(card_checksum "$CHECK_DIR/open.ppm")
	if [ "$on_checksum" = "$off_checksum" ]; then
		report ok "the opened card matches the card drawn without animation"
	else
		report bad "the opened card matches the card drawn without animation" "$on_checksum vs $off_checksum"
	fi
}

case_slow() {
	run_animation_case slow "$slow_config" slow_actions
	expect_pixel_in "$CHECK_DIR/early.ppm" "right after opening the card has begun to unroll" "$card_bottom_x" "$card_top_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/early.ppm" "right after opening the card is not whole yet" "$card_bottom_x" "$card_bottom_y" "$card_rgb"
	expect_pixel_in "$CHECK_DIR/whole.ppm" "later the card is whole" "$card_bottom_x" "$card_bottom_y" "$card_rgb"
	expect_log_lines "a slow reveal still ends" 'anim: idle popout' 1
}

if [ "${1:-}" = --session ]; then
	animation_session
	exit 0
fi

CHECK_MANGO=no
CHECK_NETWORK=no
begin_check animation
for needed in "$fake_upower_binary" "$virtual_pointer_binary" "$fake_mango_binary" "$fake_network_binary"; do
	[ -x "$needed" ] || {
		echo "FAIL: build $needed first (zig build fake-upower virtual-pointer fake-mango fake-network-manager)"
		exit 1
	}
done
command -v dbus-daemon >/dev/null 2>&1 || {
	echo "SKIP: dbus-daemon is not installed"
	exit 0
}

case_off
case_on
case_slow
case_tag_off
case_tag_on
case_row_off
case_row_on

[ "$failures" -eq 0 ]
