#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the power menu, with a private bus standing in for the
# system bus, fake-logind (logs Suspend, Reboot, PowerOff), a fake Mango
# (logs the `dispatch quit` request) and a lock command that makes a marker
# file. Keys are typed with wtype, clicks made with virtual-pointer.
#
# Main case (confirm = true): `power show` draws the panel; Right + Enter
# suspends with no question; Restart + Enter asks, Escape goes back without a
# call, Enter then Enter again reboots; a click on Shut down and a click on
# Confirm power off; Lock runs the lock command; Log out asks, then sends
# `dispatch quit` to Mango; a click on the backdrop closes.
# Refused case (confirm = false, CanPowerOff = no): Restart runs at once; the
# Shut down button is dimmed and Enter on it does nothing.
# Disabled case: the verbs reply `disabled`, nothing is drawn or logged.
set -eu

# Panel colour ([theme] surface_container) and the dimmed, selected button
# colour (surface_container_highest), as "r g b".
card_rgb='38 36 45'
dimmed_rgb='75 78 85'
# The 1280x720 output holds a 488x136 panel at x 396, y 292. A point in its
# left padding, and one on the backdrop.
panel_probe_x=404
panel_probe_y=344
outside_x=100
outside_y=600
# The row of round buttons: centres 96 apart, all at the same height. A point
# inside the Shut down circle that the icon does not cover.
button_y=344
shutdown_x=832
shutdown_dimmed_x=802
# The confirm step's Confirm button.
confirm_x=728
confirm_y=380
output_width=1280
output_height=720

start_wait_seconds=3
step_seconds=1
fake_start_seconds=1
socket_wait_tries=5
# wtype makes a new virtual keyboard each run; the shell binds it first.
wtype_wait_ms=300
main_settle_seconds=45
short_settle_seconds=25
rig_limit_seconds_main=80

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
fake_logind_binary=$script_dir/../zig-out/bin/fake-logind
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

open_menu() {
	shell_command power show >/dev/null
	sleep "$step_seconds"
}

wait_for_socket() {
	tries=0
	while [ ! -S "$1" ] && [ "$tries" -lt "$socket_wait_tries" ]; do
		sleep 1
		tries=$((tries + 1))
	done
}

# Runs inside the rig: the private bus as the system bus, fake logind with
# the case's answers, the fake Mango, then the case's actions next to the
# daemon. CHECK_LOGIND_ARGS is split into words on purpose.
power_session() {
	begin_session
	start_private_bus "$CHECK_DIR/bus-address"
	DBUS_SYSTEM_BUS_ADDRESS=$private_bus_address
	export DBUS_SYSTEM_BUS_ADDRESS
	mkdir -p "$CHECK_DIR/backlight"
	# shellcheck disable=SC2086
	"$fake_logind_binary" "$CHECK_DIR/backlight" $CHECK_LOGIND_ARGS >"$CHECK_DIR/logind.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	"$fake_mango_binary" "$CHECK_DIR/mango.sock" "$CHECK_DIR/monitors.json" \
		"$CHECK_DIR/tags.json" >"$CHECK_DIR/mango-requests.log" 2>&1 &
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
	shell_command power show >"$CHECK_DIR/show-reply.txt"
	sleep "$step_seconds"
	shoot opened
	type_keys -k Escape
	# Suspend needs no question.
	open_menu
	type_keys -k Right -k Return
	# Restart asks; Escape goes back; the second Enter asks again and the
	# third answers Confirm.
	open_menu
	type_keys -k Right -k Right -k Right -k Return
	shoot restart_asks
	type_keys -k Escape
	shoot restart_back
	type_keys -k Return
	type_keys -k Return
	# Shut down by clicks.
	open_menu
	click "$shutdown_x" "$button_y"
	shoot shutdown_asks
	click "$confirm_x" "$confirm_y"
	shoot shutdown_done
	# Lock runs the lock command.
	open_menu
	type_keys -k Return
	# Log out asks, then Mango is told to quit.
	open_menu
	type_keys -k Right -k Right -k Return
	type_keys -k Return
	# The backdrop closes.
	open_menu
	click "$outside_x" "$outside_y"
	shoot outside
	echo finished >"$CHECK_DIR/actions-done"
}

refused_actions() {
	sleep "$start_wait_seconds"
	# confirm = false: Restart runs at once.
	open_menu
	type_keys -k Right -k Right -k Right -k Return
	shoot restart_done
	# Left from Lock wraps to Shut down, which the system refuses.
	open_menu
	type_keys -k Left
	shoot dimmed
	type_keys -k Return
	shoot still_open
	type_keys -k Escape
	echo finished >"$CHECK_DIR/actions-done"
}

single_actions() {
	sleep "$start_wait_seconds"
	shell_command power show >"$CHECK_DIR/show-reply.txt"
	shell_command power toggle >"$CHECK_DIR/toggle-reply.txt"
	shell_command power hide >"$CHECK_DIR/hide-reply.txt"
	sleep "$step_seconds"
	shoot single
	echo finished >"$CHECK_DIR/actions-done"
}

# Usage: run_power_case name config actions settle_seconds logind_args
run_power_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	printf '%s\n' "$monitors_json" >"$CHECK_DIR/monitors.json"
	printf '%s\n' "$tags_json" >"$CHECK_DIR/tags.json"
	CHECK_ACTIONS=$3
	settle_seconds=$4
	CHECK_LOGIND_ARGS=$5
	export CHECK_DIR CHECK_ACTIONS CHECK_LOGIND_ARGS
	run_case "$1" "$2" ''
}

# Usage: config_for enabled confirm
config_for() {
	printf '[theme]\nicon_font = Material Icons\n[power]\nenabled = %s\nconfirm = %s\nlock_command = touch %s/lock-ran\n' "$1" "$2" "$CHECK_DIR"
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

# Usage: expect_exists file description
expect_exists() {
	if [ -e "$1" ]; then
		report ok "$2"
	else
		report bad "$2" "$1 is missing"
	fi
}

case_main() {
	rig_limit_seconds=$rig_limit_seconds_main
	CHECK_DIR=$work_dir/main-extra # config_for names it
	run_power_case main "$(config_for true true)" main_actions "$main_settle_seconds" ''
	logind_log=$CHECK_DIR/logind.log
	expect_exists "$CHECK_DIR/actions-done" "every step ran inside the rig"
	expect_log_lines "every show opens the menu" 'power: open$' 7
	expect_log_lines "every open is closed once" 'power: closed$' 7
	expect_pixel_in "$CHECK_DIR/opened.ppm" "show draws the panel" "$panel_probe_x" "$panel_probe_y" "$card_rgb"
	expect_log_lines "Suspend runs without a question" 'power: suspend$' 1
	expect_file_lines "$logind_log" "logind got Suspend once" ': Suspend$' 1
	expect_log_lines "Restart asks, and asks again after Escape" 'power: confirm restart$' 2
	expect_pixel_in "$CHECK_DIR/restart_back.ppm" "Escape leaves the question and keeps the menu open" "$panel_probe_x" "$panel_probe_y" "$card_rgb"
	expect_log_lines "Confirm runs Restart once" 'power: restart$' 1
	expect_file_lines "$logind_log" "logind got Reboot once, only after Confirm" ': Reboot$' 1
	expect_log_lines "a click on Shut down asks" 'power: confirm shutdown$' 1
	expect_log_lines "a click on Confirm shuts down" 'power: shutdown$' 1
	expect_file_lines "$logind_log" "logind got PowerOff once" ': PowerOff$' 1
	expect_other_pixel_in "$CHECK_DIR/shutdown_done.ppm" "confirming closes the menu" "$panel_probe_x" "$panel_probe_y" "$card_rgb"
	expect_log_lines "Lock is run" 'power: lock$' 1
	expect_exists "$CHECK_DIR/lock-ran" "the lock command ran"
	expect_log_lines "Log out asks first" 'power: confirm logout$' 1
	expect_log_lines "Log out is run" 'power: logout$' 1
	expect_file_has "$CHECK_DIR/mango-requests.log" "Mango was told to quit" '^dispatch quit$'
	expect_other_pixel_in "$CHECK_DIR/outside.ppm" "a click on the backdrop closes" "$panel_probe_x" "$panel_probe_y" "$card_rgb"
}

case_refused() {
	rig_limit_seconds=$rig_limit_seconds_main
	CHECK_DIR=$work_dir/refused-extra
	run_power_case refused "$(config_for true false)" refused_actions "$short_settle_seconds" 'CanPowerOff=no'
	logind_log=$CHECK_DIR/logind.log
	expect_exists "$CHECK_DIR/actions-done" "every step ran inside the rig"
	expect_log_lines "confirm = false runs Restart at once" 'power: restart$' 1
	expect_log_lines "confirm = false never asks" 'power: confirm' 0
	expect_file_lines "$logind_log" "logind got Reboot" ': Reboot$' 1
	expect_pixel_in "$CHECK_DIR/dimmed.ppm" "a refused button is drawn dimmed even when selected" "$shutdown_dimmed_x" "$button_y" "$dimmed_rgb"
	expect_pixel_in "$CHECK_DIR/still_open.ppm" "Enter on a refused button leaves the menu open" "$panel_probe_x" "$panel_probe_y" "$card_rgb"
	expect_log_lines "Enter on a refused button does not shut down" 'power: shutdown$' 0
	expect_file_lines "$logind_log" "logind got no PowerOff" ': PowerOff$' 0
}

case_disabled() {
	CHECK_DIR=$work_dir/disabled-extra
	run_power_case disabled "$(config_for false true)" single_actions "$short_settle_seconds" ''
	expect_file_has "$CHECK_DIR/show-reply.txt" "show replies disabled" '^disabled$'
	expect_file_has "$CHECK_DIR/toggle-reply.txt" "toggle replies disabled" '^disabled$'
	expect_file_has "$CHECK_DIR/hide-reply.txt" "hide replies disabled" '^disabled$'
	expect_log_lines "enabled = false logs nothing" 'power: ' 0
	expect_other_pixel_in "$CHECK_DIR/single.ppm" "enabled = false draws no panel" "$panel_probe_x" "$panel_probe_y" "$card_rgb"
}

if [ "${1:-}" = --session ]; then
	power_session
	exit 0
fi

# The fake Mango's state files; the bars need valid ones.
monitors_json='{"monitors":[{"name":"HEADLESS-1","active":true,"layout_symbol":"T","active_client":{"id":1,"title":"term","appid":"foot"}}]}'
tags_json='{"all_tags":[{"monitor":"HEADLESS-1","tags":[{"index":1,"is_active":true,"is_urgent":false,"client_count":0}],"active_tags":[1]}]}'

begin_check power
for needed in "$virtual_pointer_binary" "$fake_logind_binary" "$fake_mango_binary"; do
	[ -x "$needed" ] || {
		echo "FAIL: build $needed first (zig build virtual-pointer fake-logind fake-mango)"
		exit 1
	}
done
command -v wtype >/dev/null 2>&1 || {
	echo "SKIP: wtype is not installed"
	exit 0
}

case_main
case_refused
case_disabled

[ "$failures" -eq 0 ]
