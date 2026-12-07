#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the lock screen, with a private PAM folder
# (scripts/lock/make-test-pam.sh) that accepts only the password
# `ryoku-test`. Keys are typed with wtype.
#
# Main case: `lock` covers the bar with the lock surface (time drawn, field
# border in its normal colour), a second `lock` replies `already locked`; a
# wrong password logs `lock: auth failed`, turns the border to the error
# colour and stays locked; after the third failure the right password is
# refused until the delay is over, then it unlocks and the bar is back;
# `power show` + Enter (Lock) locks again and the right password unlocks.
# Animation case: the lock screen fades in (the animation log lines).
# Disabled case: `lock` replies `disabled` and nothing is drawn or logged.
set -eu

# Theme colours as "r g b" (src/theme.zig defaults, no config overrides).
surface_rgb='23 22 29'
field_rgb='38 36 45'
field_border_rgb='61 65 68'
on_surface_rgb='245 243 255'
error_rgb='222 97 69'
# The bar's right pill (the clock) on the 1280x720 output: a point in its
# padding, right of the clock text.
bar_probe_x=1270
bar_probe_y=18
# A point on the lock surface away from everything drawn, the field (320x48,
# centred: x 480-799, y 336-383) with its 2 px border, a point in the field
# away from the dots, and one on the border.
empty_x=100
empty_y=100
field_inner_x=500
field_inner_y=360
field_border_x=481
field_border_y=360
# The big time sits above the field: this box (rows step by one) covers its
# middle.
time_x_from=440
time_x_to=840
time_y_from=150
time_y_to=230

wtype_wait_ms=300
start_wait_seconds=3
step_seconds=1
test_password=ryoku-test
# Longer than the retry delay in src/lock/failure_delay.zig (5 s).
delay_wait_seconds=6
main_settle_seconds=40
short_settle_seconds=14
rig_limit_seconds_main=70
rig_limit_seconds_short=40

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# Usage: shoot name
shoot() {
	grim -t ppm "$CHECK_DIR/$1.ppm"
}

# Usage: type_keys wtype-args...  (types, then waits for the shell)
type_keys() {
	wtype -s "$wtype_wait_ms" "$@"
	sleep "$step_seconds"
}

# Usage: shell_reply name command args...  (the client prints nothing for
# `ok`, so its text goes to name.txt and its exit status to name.status)
shell_reply() {
	reply_name=$1
	shift
	status=0
	"$shell_binary" "$@" >"$CHECK_DIR/$reply_name.txt" 2>/dev/null || status=$?
	echo "$status" >"$CHECK_DIR/$reply_name.status"
	sleep "$step_seconds"
}

# Prints the pixels x_from..x_to-1 of one row, one "r g b" per line.
# Usage: row_pixels file x_from x_to y
row_pixels() {
	header=$(head -n "$ppm_header_lines" "$1")
	header_bytes=$(($(printf '%s' "$header" | wc -c) + 1))
	size=$(printf '%s\n' "$header" | sed -n 2p)
	width=${size% *}
	offset=$((header_bytes + ($4 * width + $2) * bytes_per_pixel))
	od -An -v -tu1 -j "$offset" -N $((($3 - $2) * bytes_per_pixel)) -w"$bytes_per_pixel" "$1" |
		sed 's/^ *//; s/  */ /g'
}

# Prints how many pixels of a box have one colour.
# Usage: count_pixels file colour x_from x_to y_from y_to
count_pixels() {
	row=$5
	total=0
	while [ "$row" -lt "$6" ]; do
		found=$(row_pixels "$1" "$3" "$4" "$row" | grep -c -x "$2" || true)
		total=$((total + found))
		row=$((row + 1))
	done
	echo "$total"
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

# Usage: expect_file_has file description pattern
expect_file_has() {
	if grep -q -- "$3" "$1" 2>/dev/null; then
		report ok "$2"
	else
		report bad "$2" "no line of \"$3\" in $1"
	fi
}

# Usage: expect_time_drawn file description
expect_time_drawn() {
	ink=$(count_pixels "$1" "$on_surface_rgb" "$time_x_from" "$time_x_to" "$time_y_from" "$time_y_to")
	if [ "$ink" -gt 0 ]; then
		report ok "$2"
	else
		report bad "$2" "no text-coloured pixel in the time box"
	fi
}

# Runs inside the rig: the daemon, with the case's actions next to it.
lock_session() {
	begin_session
	sleep "$step_seconds"
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

main_actions() {
	sleep "$start_wait_seconds"
	shoot before
	shell_reply lock-reply lock
	shoot locked
	shell_reply second-lock-reply lock
	# Wrong password: the border turns to the error colour.
	type_keys wrong -k Return
	shoot wrong
	# Two more wrong ones make three failures; now the delay applies.
	type_keys wrong -k Return
	type_keys wrong -k Return
	type_keys "$test_password" -k Return
	shoot refused
	# The refused try kept what was typed, so Enter alone retries it.
	sleep "$delay_wait_seconds"
	type_keys -k Return
	shoot unlocked
	# The power menu's Lock locks again.
	shell_reply show power show
	shoot menu
	type_keys -k Return
	shoot locked_again
	type_keys "$test_password" -k Return
	shoot unlocked_again
	# An open clipboard picker closes when the screen locks.
	shell_reply show-clipboard clipboard show
	shoot picker
	shell_reply lock-over-picker lock
	shoot locked_over_picker
	type_keys "$test_password" -k Return
	shoot unlocked_over_picker
	echo finished >"$CHECK_DIR/actions-done"
}

animation_actions() {
	sleep "$start_wait_seconds"
	shell_reply lock-reply lock
	sleep "$step_seconds"
	shoot locked
	type_keys "$test_password" -k Return
	echo finished >"$CHECK_DIR/actions-done"
}

disabled_actions() {
	sleep "$start_wait_seconds"
	shell_reply lock-reply lock
	shoot single
	echo finished >"$CHECK_DIR/actions-done"
}

# Usage: run_lock_case name config actions settle_seconds
run_lock_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	CHECK_ACTIONS=$3
	settle_seconds=$4
	export CHECK_DIR CHECK_ACTIONS
	run_case "$1" "$2" ''
}

# Usage: config_for enabled animation
config_for() {
	printf '[theme]\nicon_font = Material Icons\n[power]\nenabled = true\n[clipboard]\nenabled = true\n[lock]\nenabled = %s\npam_config_dir = %s\n[animation]\nenabled = %s\n' \
		"$1" "$work_dir/pam" "$2"
}

case_main() {
	rig_limit_seconds=$rig_limit_seconds_main
	run_lock_case main "$(config_for true false)" main_actions "$main_settle_seconds"
	expect_file_has "$CHECK_DIR/actions-done" "every step ran inside the rig" finished
	expect_pixel_in "$CHECK_DIR/before.ppm" "the bar is drawn before the lock" "$bar_probe_x" "$bar_probe_y" "$field_rgb"
	expect_file_has "$CHECK_DIR/lock-reply.status" "lock replies ok (exit 0)" '^0$'
	expect_log_lines "the compositor locks the screen" 'lock: locked$' 3
	expect_pixel_in "$CHECK_DIR/locked.ppm" "the lock surface covers the bar" "$bar_probe_x" "$bar_probe_y" "$surface_rgb"
	expect_pixel_in "$CHECK_DIR/locked.ppm" "the lock surface has the surface colour" "$empty_x" "$empty_y" "$surface_rgb"
	expect_pixel_in "$CHECK_DIR/locked.ppm" "the password field is drawn" "$field_inner_x" "$field_inner_y" "$field_rgb"
	expect_pixel_in "$CHECK_DIR/locked.ppm" "the field border is normal before a try" "$field_border_x" "$field_border_y" "$field_border_rgb"
	expect_time_drawn "$CHECK_DIR/locked.ppm" "the time is drawn above the field"
	expect_file_has "$CHECK_DIR/second-lock-reply.txt" "lock while locked replies already locked" '^already locked$'
	expect_pixel_in "$CHECK_DIR/wrong.ppm" "a wrong password turns the border to the error colour" "$field_border_x" "$field_border_y" "$error_rgb"
	expect_pixel_in "$CHECK_DIR/wrong.ppm" "a wrong password stays locked" "$empty_x" "$empty_y" "$surface_rgb"
	expect_log_lines "three wrong passwords are logged" 'lock: auth failed$' 3
	expect_pixel_in "$CHECK_DIR/refused.ppm" "the right password during the delay does not unlock" "$empty_x" "$empty_y" "$surface_rgb"
	expect_log_lines "the lock is undone only after the delay" 'lock: unlocked$' 3
	expect_pixel_in "$CHECK_DIR/unlocked.ppm" "the bar is back after the right password" "$bar_probe_x" "$bar_probe_y" "$field_rgb"
	expect_file_has "$CHECK_DIR/show.status" "power show opens the menu (exit 0)" '^0$'
	expect_pixel_in "$CHECK_DIR/locked_again.ppm" "the power menu's Lock locks" "$empty_x" "$empty_y" "$surface_rgb"
	expect_pixel_in "$CHECK_DIR/unlocked_again.ppm" "the right password unlocks again" "$bar_probe_x" "$bar_probe_y" "$field_rgb"
	expect_file_has "$CHECK_DIR/lock-over-picker.status" "lock with the clipboard picker open replies ok" '^0$'
	expect_pixel_in "$CHECK_DIR/locked_over_picker.ppm" "locking over the picker shows only the lock screen" "$empty_x" "$empty_y" "$surface_rgb"
	expect_pixel_in "$CHECK_DIR/unlocked_over_picker.ppm" "the bar is back after unlocking" "$bar_probe_x" "$bar_probe_y" "$field_rgb"
}

case_animation() {
	rig_limit_seconds=$rig_limit_seconds_short
	run_lock_case animation "$(config_for true true)" animation_actions "$short_settle_seconds"
	expect_log_lines "the lock screen fades in" 'anim: start lock in$' 1
	expect_log_lines "the fade ends" 'anim: idle lock after' 1
	expect_pixel_in "$CHECK_DIR/locked.ppm" "the faded-in screen has its full colours" "$empty_x" "$empty_y" "$surface_rgb"
	expect_log_lines "the right password unlocks" 'lock: unlocked$' 1
}

case_disabled() {
	rig_limit_seconds=$rig_limit_seconds_short
	run_lock_case disabled "$(config_for false false)" disabled_actions "$short_settle_seconds"
	expect_file_has "$CHECK_DIR/lock-reply.txt" "enabled = false replies disabled" '^disabled$'
	expect_log_lines "enabled = false logs nothing about the lock" 'lock: ' 0
	expect_pixel_in "$CHECK_DIR/single.ppm" "enabled = false draws no lock surface" "$bar_probe_x" "$bar_probe_y" "$field_rgb"
}

if [ "${1:-}" = --session ]; then
	lock_session
	exit 0
fi

begin_check lock
command -v wtype >/dev/null 2>&1 || {
	echo "SKIP: wtype is not installed"
	exit 0
}
sh "$script_dir/lock/make-test-pam.sh" "$work_dir/pam"

case_main
case_animation
case_disabled

[ "$failures" -eq 0 ]
