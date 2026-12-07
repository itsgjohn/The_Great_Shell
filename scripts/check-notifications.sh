#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the notification server and its popups, on a private
# session bus with dbus-monitor recording the server's signals.
#
# Main case (top right, timeout_ms = 1500): a notify-send card appears in
# the corner and expires (NotificationClosed reason 1); the close spot
# dismisses (reason 2); an action button sends ActionInvoked with its key; a
# critical card outlives the timeout; `notifications clear` closes it; a
# replace_id updates in place (one card); a repeat keeps its id; `dnd on`
# hides new cards while `notifications list` still shows them.
# DND config case: `dnd = true` shows no card but keeps the history.
# Corner case: bottom_left with animation on slides the card in there.
# Disabled case: `enabled = false` claims no bus name.
set -eu

# Card colour ([theme] surface_container) as "r g b".
card_rgb='38 36 45'
output_width=1280
output_height=720
# The bar is 36 px high; a top card starts 12 px below it and 12 px from
# the right edge, 360 px wide: x 908-1267, from y 48.
probe_x=914
probe_y=78
# Where a second card would be: the first ("Version 1", no body) is 68 px
# high, then an 8 px gap.
second_probe_y=154
# The close spot at the right end of the card's first row.
close_x=1244
close_y=72
# The only action button of the "Act" card (one body line), across the
# card's inner width at y 132-159.
action_x=1088
action_y=146
# A bottom-left card with one body line: x 12-371, y 620-707.
bottom_probe_x=18
bottom_probe_y=678

main_config='[notifications]
enabled = true
timeout_ms = 1500'
dnd_config="$main_config
dnd = true"
corner_config="$main_config
corner = bottom_left
[animation]
enabled = true"
disabled_config='[notifications]
enabled = false'

start_wait_seconds=3
step_seconds=1
# Longer than timeout_ms, so a normal card has expired by then.
expiry_wait_seconds=3
main_settle_seconds=30
short_settle_seconds=8
main_rig_limit_seconds=60

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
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

# Usage: shell_command args...
# Runs the shell's client with the reply going to stdout.
shell_command() {
	"$shell_binary" "$@" 2>/dev/null || true
}

# Runs inside the rig: the private bus, a signal recorder, the pointer and
# the case's actions next to the daemon.
notification_session() {
	begin_session
	start_private_bus "$CHECK_DIR/bus-address"
	DBUS_SESSION_BUS_ADDRESS=$private_bus_address
	export DBUS_SESSION_BUS_ADDRESS
	dbus-monitor --session "type='signal',interface='org.freedesktop.Notifications'" \
		>"$CHECK_DIR/signals.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	mkfifo "$CHECK_DIR/pointer.in"
	"$virtual_pointer_binary" --stdin "$output_width" "$output_height" \
		<>"$CHECK_DIR/pointer.in" >"$CHECK_DIR/pointer.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

# Usage: notify args...  (notify-send that never waits and prints the id)
notify() {
	notify-send -p "$@" 2>>"$CHECK_DIR/notify.log" || true
}

list_names() {
	dbus-send --session --print-reply --dest=org.freedesktop.DBus \
		/org/freedesktop/DBus org.freedesktop.DBus.ListNames >"$CHECK_DIR/names.txt" 2>&1 || true
}

main_actions() {
	sleep "$start_wait_seconds"
	list_names
	notify -a checker "First" "Hello world" >/dev/null
	sleep "$step_seconds"
	shoot shown
	sleep "$expiry_wait_seconds"
	shoot expired

	notify -a checker -t 0 "Close me" >/dev/null
	sleep "$step_seconds"
	point move "$close_x" "$close_y"
	point click
	sleep "$step_seconds"
	shoot dismissed

	gdbus call --session --dest org.freedesktop.Notifications \
		--object-path /org/freedesktop/Notifications \
		--method org.freedesktop.Notifications.Notify \
		checker 0 '' 'Act' 'Pick one' "['default', 'Open', 'reply', 'Reply']" '{}' 0 \
		>/dev/null 2>&1 || true
	sleep "$step_seconds"
	shoot action
	point move "$action_x" "$action_y"
	point click
	sleep "$step_seconds"

	notify -a checker -u critical "Critical" >/dev/null
	sleep "$expiry_wait_seconds"
	shoot critical
	if "$shell_binary" notifications clear 2>/dev/null; then
		echo succeeded >"$CHECK_DIR/clear.txt"
	fi
	sleep "$step_seconds"
	shoot cleared

	first_id=$(notify -a checker -t 0 "Version 1")
	notify -a checker -t 0 -r "$first_id" "Version 2" >/dev/null
	sleep "$step_seconds"
	shoot replaced
	shell_command notifications list >"$CHECK_DIR/list-replaced.txt"
	shell_command notifications clear >/dev/null

	same_first=$(notify -a checker -t 0 "Same" "body")
	same_second=$(notify -a checker -t 0 "Same" "body")
	echo "$same_first $same_second" >"$CHECK_DIR/repeat-ids.txt"
	shell_command notifications list >"$CHECK_DIR/list-repeat.txt"
	shell_command notifications clear >/dev/null
	sleep "$step_seconds"

	shell_command dnd on >"$CHECK_DIR/dnd-reply.txt"
	notify -a checker -t 0 "Quiet" >/dev/null
	sleep "$step_seconds"
	shoot dnd
	shell_command notifications list >"$CHECK_DIR/list-dnd.txt"
	shell_command dnd off >/dev/null
}

# One notification, a screenshot and the history; for the short cases.
single_actions() {
	sleep "$start_wait_seconds"
	list_names
	notify -a checker -t 0 "Single" "one line" >/dev/null
	sleep "$step_seconds"
	shoot single
	shell_command notifications list >"$CHECK_DIR/list.txt"
}

# Usage: run_notification_case name config actions settle_seconds
run_notification_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	CHECK_ACTIONS=$3
	settle_seconds=$4
	export CHECK_DIR CHECK_ACTIONS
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

# Usage: expect_signal description member first_value second_value
# dbus-monitor prints a signal's arguments on the lines after its header,
# such as `uint32 2` then `uint32 1`, or `string "reply"`.
expect_signal() {
	if grep -A2 "member=$2" "$CHECK_DIR/signals.log" | tr '\n' ' ' |
		grep -q "uint32 $3 *[a-z0-9]* *\"*$4[\" ]"; then
		report ok "$1"
	else
		report bad "$1" "no $2 $3 $4 in the recorded signals"
	fi
}

case_main() {
	rig_limit_seconds=$main_rig_limit_seconds
	run_notification_case main "$main_config" main_actions "$main_settle_seconds"
	expect_file_has "$CHECK_DIR/names.txt" "the server owns its bus name" 'org.freedesktop.Notifications'
	expect_log_lines "the server says it serves" 'notifications: serving$' 1
	expect_log_lines "notify-send is logged" 'notifications: 1 from checker$' 1
	expect_pixel_in "$CHECK_DIR/shown.ppm" "a card appears in the top right corner" "$probe_x" "$probe_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/expired.ppm" "the card goes after timeout_ms" "$probe_x" "$probe_y" "$card_rgb"
	expect_log_lines "the expiry is logged with reason 1" 'notifications: closed 1 (1)$' 1
	expect_signal "NotificationClosed reports the expiry" NotificationClosed 1 1
	expect_other_pixel_in "$CHECK_DIR/dismissed.ppm" "the close spot removes the card" "$probe_x" "$probe_y" "$card_rgb"
	expect_signal "the close spot sends reason 2" NotificationClosed 2 2
	expect_pixel_in "$CHECK_DIR/action.ppm" "a card with an action shows" "$probe_x" "$probe_y" "$card_rgb"
	expect_log_lines "the action button is logged" 'notifications: action 3 reply$' 1
	expect_signal "the action button sends ActionInvoked with its key" ActionInvoked 3 reply
	expect_pixel_in "$CHECK_DIR/critical.ppm" "a critical card outlives the timeout" "$probe_x" "$probe_y" "$card_rgb"
	expect_file_has "$CHECK_DIR/clear.txt" "notifications clear succeeds" '^succeeded$'
	expect_signal "clear dismisses the critical card" NotificationClosed 4 2
	expect_other_pixel_in "$CHECK_DIR/cleared.ppm" "clear removes the card" "$probe_x" "$probe_y" "$card_rgb"
	expect_pixel_in "$CHECK_DIR/replaced.ppm" "the replaced card shows" "$probe_x" "$probe_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/replaced.ppm" "a replacement makes no second card" "$probe_x" "$second_probe_y" "$card_rgb"
	expect_file_has "$CHECK_DIR/list-replaced.txt" "the history holds the new text" 'Version 2'
	expect_file_lacks "$CHECK_DIR/list-replaced.txt" "the history drops the old text" 'Version 1'
	repeat_ids=$(cat "$CHECK_DIR/repeat-ids.txt")
	if [ "${repeat_ids% *}" = "${repeat_ids#* }" ] && [ -n "${repeat_ids% *}" ]; then
		report ok "a repeat keeps its id"
	else
		report bad "a repeat keeps its id" "ids: $repeat_ids"
	fi
	expect_log_lines "a repeat is one history entry" 'Same' 0
	repeat_lines=$(grep -c 'Same' "$CHECK_DIR/list-repeat.txt" || true)
	if [ "$repeat_lines" = 1 ]; then
		report ok "the history lists a repeat once"
	else
		report bad "the history lists a repeat once" "found $repeat_lines lines"
	fi
	expect_file_has "$CHECK_DIR/dnd-reply.txt" "dnd on answers on" '^on$'
	expect_log_lines "dnd is logged" 'notifications: dnd on$' 1
	expect_other_pixel_in "$CHECK_DIR/dnd.ppm" "do not disturb shows no card" "$probe_x" "$probe_y" "$card_rgb"
	expect_file_has "$CHECK_DIR/list-dnd.txt" "do not disturb keeps the history" 'Quiet'
}

case_dnd_config() {
	run_notification_case dndconfig "$dnd_config" single_actions "$short_settle_seconds"
	expect_other_pixel_in "$CHECK_DIR/single.ppm" "dnd = true shows no card" "$probe_x" "$probe_y" "$card_rgb"
	expect_file_has "$CHECK_DIR/list.txt" "dnd = true keeps the history" 'Single'
}

case_corner() {
	run_notification_case corner "$corner_config" single_actions "$short_settle_seconds"
	expect_pixel_in "$CHECK_DIR/single.ppm" "a bottom_left card shows in that corner" "$bottom_probe_x" "$bottom_probe_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/single.ppm" "nothing shows in the top right" "$probe_x" "$probe_y" "$card_rgb"
	expect_log_lines "with animation on the card slides in" 'anim: start notification in$' 1
}

case_disabled() {
	run_notification_case disabled "$disabled_config" single_actions "$short_settle_seconds"
	expect_file_lacks "$CHECK_DIR/names.txt" "enabled = false claims no bus name" 'org.freedesktop.Notifications'
	expect_log_lines "enabled = false logs nothing" 'notifications:' 0
	expect_other_pixel_in "$CHECK_DIR/single.ppm" "enabled = false shows no card" "$probe_x" "$probe_y" "$card_rgb"
}

if [ "${1:-}" = --session ]; then
	notification_session
	exit 0
fi

begin_check notifications
[ -x "$virtual_pointer_binary" ] || {
	echo "FAIL: build $virtual_pointer_binary first (zig build virtual-pointer)"
	exit 1
}
for needed in dbus-daemon dbus-monitor notify-send gdbus dbus-send; do
	command -v "$needed" >/dev/null 2>&1 || {
		echo "SKIP: $needed is not installed"
		exit 0
	}
done

case_main
case_dnd_config
case_corner
case_disabled

[ "$failures" -eq 0 ]
