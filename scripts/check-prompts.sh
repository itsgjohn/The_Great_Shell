#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the password prompt card, drawn for the polkit agent and
# the keyring prompter. Everything outside the shell is a fake on a private
# bus: fake-polkit (polkitd) with fake-polkit-helper (the PAM helper, which
# accepts only `ryoku-test`), and fake-keyring-client (gnome-keyring-daemon).
# Keys are typed with wtype, the backdrop is clicked with virtual-pointer.
#
# Polkit case (three requests one after the other): the card is drawn and
# `polkit: request` is logged; a wrong password logs `polkit: failure`, the
# card stays and its field border turns to the error colour (like upstream,
# polkit's helper allows three tries); the right password logs
# `polkit: success` and the fake sees `reply ok`; Escape and a click on the
# backdrop both log `polkit: cancelled` and the fake sees an error.
# Keyring case: the card is drawn; the right password makes the client print
# `secret ok`; Escape makes it print `reply no`; a confirm prompt answers
# `reply yes` on Return.
# Disabled cases: `[polkit] enabled = false` registers no agent (the fake
# sees none), `[keyring] enabled = false` does not own the prompter's name.
set -eu

# Theme colours as "r g b" (src/theme.zig defaults, no config overrides).
card_rgb='38 36 45'
field_border_rgb='75 78 85'
error_rgb='222 97 69'
# The card is 460 px wide and 356 px high with one field, centred on the
# 1280x720 output (x 410-869, y 182-537): a point in its padding, the left
# edge of the field's border (x 434-435, y 374-421), and a backdrop point.
card_probe_x=420
card_probe_y=190
border_probe_x=435
border_probe_y=398
backdrop_x=100
backdrop_y=600
output_width=1280
output_height=720

wtype_wait_ms=300
start_wait_seconds=3
step_seconds=1
test_password=ryoku-test
settle_seconds_main=45
settle_seconds_short=14
rig_limit_main=80
rig_limit_short=40
# Seconds the fakes wait for their peer before giving up.
fake_timeout_seconds=40
disabled_wait_seconds=6

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
fake_polkit_binary=$script_dir/../zig-out/bin/fake-polkit
fake_helper_binary=$script_dir/../zig-out/bin/fake-polkit-helper
fake_keyring_binary=$script_dir/../zig-out/bin/fake-keyring-client
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# Usage: shoot name
shoot() {
	grim -t ppm "$CHECK_DIR/$1.ppm"
}

# Usage: point command...
point() {
	echo "$*" >"$CHECK_DIR/pointer.in"
}

# Usage: type_keys wtype-args...  (types, then waits for the shell)
type_keys() {
	wtype -s "$wtype_wait_ms" "$@"
	sleep "$step_seconds"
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

# Usage: expect_file_lines file description pattern count
expect_file_lines() {
	found=$(grep -c -- "$3" "$1" 2>/dev/null || true)
	if [ "$found" = "$4" ]; then
		report ok "$2"
	else
		report bad "$2" "found $found lines of \"$3\" in $1, wanted $4"
	fi
}

# Runs inside the rig: a private system bus (for polkit) and a private
# session bus (for the keyring), the fake polkitd when the case wants one,
# then the case's actions next to the daemon.
prompt_session() {
	begin_session
	start_private_bus "$CHECK_DIR/system-address"
	DBUS_SYSTEM_BUS_ADDRESS=$private_bus_address
	start_private_bus "$CHECK_DIR/session-address"
	DBUS_SESSION_BUS_ADDRESS=$private_bus_address
	XDG_SESSION_ID=1
	export DBUS_SYSTEM_BUS_ADDRESS DBUS_SESSION_BUS_ADDRESS XDG_SESSION_ID
	mkfifo "$CHECK_DIR/pointer.in"
	"$virtual_pointer_binary" --stdin "$output_width" "$output_height" \
		<>"$CHECK_DIR/pointer.in" >"$CHECK_DIR/pointer.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	if [ -n "$CHECK_POLKIT_ARGS" ]; then
		# shellcheck disable=SC2086 # the arguments are split into words on purpose
		"$fake_polkit_binary" $CHECK_POLKIT_ARGS >"$CHECK_DIR/polkit.out" 2>&1 &
		session_extra_pids="$session_extra_pids $!"
		sleep "$step_seconds"
	fi
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

# Usage: keyring_client name expected [type]  (runs one fake client to its end)
keyring_client() {
	"$fake_keyring_binary" "$2" "${3:-password}" "$fake_timeout_seconds" >"$CHECK_DIR/$1.out" 2>&1 &
	echo "$!" >>"$CHECK_DIR/client.pids"
	sleep "$start_wait_seconds"
}

polkit_actions() {
	sleep "$start_wait_seconds"
	shoot card
	type_keys wrong -k Return
	shoot wrong
	type_keys "$test_password" -k Return
	shoot second_card
	type_keys -k Escape
	shoot third_card
	point move "$backdrop_x" "$backdrop_y"
	point click
	sleep "$step_seconds"
	shoot gone
	echo finished >"$CHECK_DIR/actions-done"
}

keyring_actions() {
	sleep "$step_seconds"
	keyring_client right "$test_password"
	shoot card
	type_keys "$test_password" -k Return
	shoot after_right
	keyring_client cancelled "$test_password"
	type_keys -k Escape
	shoot after_cancel
	keyring_client confirm none confirm
	shoot confirm_card
	type_keys -k Return
	dbus-send --session --print-reply --dest=org.freedesktop.DBus \
		/org/freedesktop/DBus org.freedesktop.DBus.ListNames >"$CHECK_DIR/names.txt" 2>&1 || true
	stop_clients
	echo finished >"$CHECK_DIR/actions-done"
}

# Stops the fake keyring clients still running (they stop by themselves when
# done, this covers a failed run).
stop_clients() {
	[ -f "$CHECK_DIR/client.pids" ] || return 0
	# shellcheck disable=SC2046 # one pid per word
	kill $(cat "$CHECK_DIR/client.pids") 2>/dev/null || true
}

disabled_actions() {
	sleep "$disabled_wait_seconds"
	dbus-send --session --print-reply --dest=org.freedesktop.DBus \
		/org/freedesktop/DBus org.freedesktop.DBus.ListNames >"$CHECK_DIR/names.txt" 2>&1 || true
	shoot idle
	echo finished >"$CHECK_DIR/actions-done"
}

# Usage: config_for polkit_enabled keyring_enabled
config_for() {
	printf '[theme]\nicon_font = Material Icons\n[polkit]\nenabled = %s\nhelper = %s\nhelper_socket = %s\n[keyring]\nenabled = %s\n' \
		"$1" "$fake_helper_binary" "$work_dir/no-such-socket" "$2"
}

# Usage: run_prompt_case name config actions settle limit polkit_args
run_prompt_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	CHECK_ACTIONS=$3
	settle_seconds=$4
	rig_limit_seconds=$5
	CHECK_POLKIT_ARGS=$6
	export CHECK_DIR CHECK_ACTIONS CHECK_POLKIT_ARGS
	run_case "$1" "$2" ''
	expect_file_lines "$CHECK_DIR/actions-done" "$1: every step ran inside the rig" finished 1
}

case_polkit() {
	run_prompt_case polkit "$(config_for true false)" polkit_actions "$settle_seconds_main" "$rig_limit_main" \
		"--rounds 3 --timeout $fake_timeout_seconds"
	expect_file_lines "$CHECK_DIR/polkit.out" "the agent registers" '^registered' 1
	expect_log_lines "three requests are logged" 'polkit: request org.ryoku.test.action$' 3
	expect_pixel_in "$CHECK_DIR/card.ppm" "the card is drawn" "$card_probe_x" "$card_probe_y" "$card_rgb"
	expect_pixel_in "$CHECK_DIR/card.ppm" "the field border is normal before a try" "$border_probe_x" "$border_probe_y" "$field_border_rgb"
	expect_log_lines "a wrong password logs one failure" 'polkit: failure$' 1
	expect_pixel_in "$CHECK_DIR/wrong.ppm" "the card stays after a wrong password" "$card_probe_x" "$card_probe_y" "$card_rgb"
	expect_pixel_in "$CHECK_DIR/wrong.ppm" "a wrong password turns the border to the error colour" "$border_probe_x" "$border_probe_y" "$error_rgb"
	expect_log_lines "the right password succeeds" 'polkit: success$' 1
	expect_file_lines "$CHECK_DIR/polkit.out" "the fake polkitd sees success" '^reply ok' 1
	expect_pixel_in "$CHECK_DIR/second_card.ppm" "the next request draws a new card" "$card_probe_x" "$card_probe_y" "$card_rgb"
	expect_pixel_in "$CHECK_DIR/second_card.ppm" "the new card starts with a normal border" "$border_probe_x" "$border_probe_y" "$field_border_rgb"
	expect_log_lines "Escape and a backdrop click cancel" 'polkit: cancelled$' 2
	expect_file_lines "$CHECK_DIR/polkit.out" "the fake polkitd sees both cancels" '^reply error' 2
	expect_pixel_in "$CHECK_DIR/third_card.ppm" "the third request draws a card" "$card_probe_x" "$card_probe_y" "$card_rgb"
	got=$(read_pixel "$CHECK_DIR/gone.ppm" "$card_probe_x" "$card_probe_y")
	if [ "$got" != "$card_rgb" ]; then
		report ok "the card is gone after the last cancel"
	else
		report bad "the card is gone after the last cancel" "still $got"
	fi
	expect_file_lines "$work_dir/polkit/daemon.log" "no password in the log" "$test_password" 0
}

case_keyring() {
	run_prompt_case keyring "$(config_for false true)" keyring_actions "$settle_seconds_main" "$rig_limit_main" ''
	expect_file_lines "$CHECK_DIR/names.txt" "the shell owns the prompter's name" 'org.gnome.keyring.SystemPrompter' 1
	expect_pixel_in "$CHECK_DIR/card.ppm" "the card is drawn for a password prompt" "$card_probe_x" "$card_probe_y" "$card_rgb"
	expect_file_lines "$CHECK_DIR/right.out" "the right password reaches the client" '^secret ok' 1
	expect_file_lines "$CHECK_DIR/right.out" "the client sees yes" '^reply yes' 1
	expect_file_lines "$CHECK_DIR/cancelled.out" "Escape tells the client no" '^reply no' 1
	expect_file_lines "$CHECK_DIR/confirm.out" "Return on a confirm prompt tells the client yes" '^reply yes' 1
	expect_log_lines "three prompts are logged" 'keyring: prompt ' 3
	expect_log_lines "the answers are logged" 'keyring: reply ' 3
	got=$(read_pixel "$CHECK_DIR/after_right.ppm" "$card_probe_x" "$card_probe_y")
	if [ "$got" != "$card_rgb" ]; then
		report ok "the card is gone after the answer"
	else
		report bad "the card is gone after the answer" "still $got"
	fi
	expect_pixel_in "$CHECK_DIR/confirm_card.ppm" "a confirm prompt draws a card too" "$card_probe_x" "$((card_probe_y + 50))" "$card_rgb"
	expect_file_lines "$work_dir/keyring/daemon.log" "no password in the log" "$test_password" 0
}

case_disabled() {
	run_prompt_case disabled "$(config_for false false)" disabled_actions "$settle_seconds_short" "$rig_limit_short" \
		"--timeout $disabled_wait_seconds"
	expect_file_lines "$CHECK_DIR/polkit.out" "polkit disabled: the fake sees no agent" '^registered' 0
	expect_file_lines "$CHECK_DIR/names.txt" "keyring disabled: the name is not owned" 'org.gnome.keyring.SystemPrompter' 0
	expect_log_lines "disabled: nothing about polkit is logged" 'polkit: ' 0
	expect_log_lines "disabled: nothing about the keyring is logged" 'keyring: ' 0
}

if [ "${1:-}" = --session ]; then
	prompt_session
	exit 0
fi

begin_check prompts
for needed in "$virtual_pointer_binary" "$fake_polkit_binary" "$fake_helper_binary" "$fake_keyring_binary"; do
	[ -x "$needed" ] || {
		echo "FAIL: build $needed first (zig build virtual-pointer fake-polkit fake-polkit-helper fake-keyring-client)"
		exit 1
	}
done
for needed in wtype grim dbus-daemon dbus-send; do
	command -v "$needed" >/dev/null 2>&1 || {
		echo "SKIP: $needed is not installed"
		exit 0
	}
done

case_polkit
case_keyring
case_disabled

[ "$failures" -eq 0 ]
