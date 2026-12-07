#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the Mango IPC client: no Mango at all, a fake Mango with
# two monitors, and a bar that needs nothing from Mango.
set -eu

default_rgb='23 22 29'
# A pixel this far from the bar edge is clear of the pills.
edge_margin=3
probe_x=2
# How often, one second apart, the session looks for the fake socket.
socket_wait_tries=5
monitors_json='{"monitors":[{"name":"HEADLESS-1","active":true,"layout_symbol":"T","active_client":{"id":1,"title":"term","appid":"foot"}},{"name":"DP-2","active":false,"layout_symbol":"T","active_client":{"id":null,"title":null,"appid":null}}]}'
tags_json='{"all_tags":[{"monitor":"HEADLESS-1","tags":[{"index":1,"is_active":false,"is_urgent":false,"client_count":0},{"index":2,"is_active":true,"is_urgent":false,"client_count":1}],"active_tags":[2]},{"monitor":"DP-2","tags":[{"index":1,"is_active":true,"is_urgent":false,"client_count":0}],"active_tags":[1]}]}'

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
fake_mango_binary=$script_dir/../zig-out/bin/fake-mango
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

wait_for_socket() {
	tries=0
	while [ ! -S "$1" ] && [ "$tries" -lt "$socket_wait_tries" ]; do
		sleep 1
		tries=$((tries + 1))
	done
}

# Runs inside the rig. With CHECK_MANGO_DIR set, starts the fake Mango there
# and points the daemon at it; otherwise the daemon sees no Mango at all.
mango_session() {
	unset MANGO_INSTANCE_SIGNATURE
	if [ -n "$CHECK_MANGO_DIR" ]; then
		socket=$CHECK_MANGO_DIR/mango.sock
		"$fake_mango_binary" "$socket" "$CHECK_MANGO_DIR/monitors.json" \
			"$CHECK_MANGO_DIR/tags.json" >"$CHECK_MANGO_DIR/requests.log" 2>&1 &
		# Read by daemon_session, which stops it with the daemon.
		session_helper_pid=$!
		wait_for_socket "$socket"
		MANGO_INSTANCE_SIGNATURE=$socket
		export MANGO_INSTANCE_SIGNATURE
	fi
	daemon_session
}

# Makes a folder with the fake Mango's state files and points the next case at it.
use_fake_mango() {
	CHECK_MANGO_DIR=$work_dir/$1-mango
	mkdir -p "$CHECK_MANGO_DIR"
	printf '%s\n' "$monitors_json" >"$CHECK_MANGO_DIR/monitors.json"
	printf '%s\n' "$tags_json" >"$CHECK_MANGO_DIR/tags.json"
	requests=$CHECK_MANGO_DIR/requests.log
}

# Usage: expect_request_lines description count
expect_request_lines() {
	found=$(grep -c -E '^watch all-(monitors|tags)$' "$requests" || true)
	if [ "$found" = "$2" ]; then
		report ok "$1"
	else
		report bad "$1" "fake Mango got $found watch requests, wanted $2"
	fi
}

case_no_mango() {
	CHECK_MANGO_DIR=
	run_case unset '' ''
	expect_log_lines "an unset socket variable logs one warning" \
		'mango: MANGO_INSTANCE_SIGNATURE not set, tags and title stay empty' 1
	expect_log_lines "and no other mango line" 'mango:' 1
	expect_pixel "the bar is still drawn" "$probe_x" "$edge_margin" "$default_rgb"
}

case_fake_mango() {
	use_fake_mango fake
	run_case fake '' ''
	expect_log_lines "the first state is logged" \
		'mango: 2 monitor(s), focused HEADLESS-1, tags 2$' 1
	expect_request_lines "the daemon watches monitors and tags" 2
	expect_log_lines "and no mango warning" '^warning: mango:' 0
}

case_bar_without_mango() {
	use_fake_mango clock
	run_case clock "[bar]
left = clock
center = clock" ''
	expect_log_lines "a bar without tags or title logs nothing about Mango" 'mango:' 0
	expect_request_lines "and never connects to Mango" 0
}

if [ "${1:-}" = --session ]; then
	mango_session
	exit 0
fi

begin_check mango
[ -x "$fake_mango_binary" ] || {
	echo "FAIL: build the fake server first with zig build fake-mango"
	exit 1
}
export CHECK_MANGO_DIR

case_no_mango
case_fake_mango
case_bar_without_mango

[ "$failures" -eq 0 ]
