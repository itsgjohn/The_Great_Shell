# shellcheck shell=sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Shared parts of the headless checks (check-config.sh, check-draw.sh, ...):
# start the daemon with a scratch config inside the rig, start and always stop
# private D-Bus daemons, read pixels, count failures.
# Loaded with `.` by a check script, which must set script_dir and work_dir
# and answer `--session` by calling daemon_session.

# Seconds the daemon runs before the config file is rewritten, and the rig's settle time.
rewrite_delay_seconds=1
settle_seconds=3
rig_limit_seconds=30
ppm_header_lines=3
bytes_per_pixel=3

# script_dir is set by the check script that loads this file.
# shellcheck disable=SC2154
shell_binary=$script_dir/../zig-out/bin/ryoku-shell
failures=0
# Seconds to wait for a private bus to print its address.
bus_wait_tries=10
# Set by a check's session when it starts a helper next to the daemon.
session_helper_pid=
# Other processes the session started, stopped with the daemon.
session_extra_pids=
# Private buses and sound servers this session started, stopped with SIGKILL
# together with the daemon.
session_bus_pids=
daemon_pid=

clean_up() {
	if [ -n "$work_dir" ]; then
		kill_recorded_buses
		rm -rf "$work_dir"
	fi
}

# Usage: kill_daemons pid...
# Daemons started here inherit a blocked SIGTERM, so only SIGKILL stops them.
# A pid is killed only while it still names a daemon a check starts
# (dbus-daemon, pipewire, wireplumber), never a reused pid.
kill_daemons() {
	for daemon_pid_to_kill in "$@"; do
		case $(cat "/proc/$daemon_pid_to_kill/comm" 2>/dev/null) in
		dbus-daemon | pipewire | wireplumber)
			kill -KILL "$daemon_pid_to_kill" 2>/dev/null || true
			;;
		esac
	done
}

# Usage: record_daemon pid
# Has the session and the check both stop the daemon with SIGKILL.
record_daemon() {
	session_bus_pids="$session_bus_pids $1"
	if [ -n "${CHECK_BUS_PIDS:-}" ]; then
		echo "$1" >>"$CHECK_BUS_PIDS"
	fi
}

# Kills every daemon a session recorded in the check's pid file, in case the
# session itself was killed before it could clean up.
kill_recorded_buses() {
	bus_pids_file=$work_dir/bus.pids
	[ -f "$bus_pids_file" ] || return 0
	# shellcheck disable=SC2046 # one pid per word
	kill_daemons $(cat "$bus_pids_file")
	rm -f "$bus_pids_file"
}

# Usage: start_private_bus address_file
# Starts a private dbus-daemon and sets private_bus_pid and private_bus_address.
# The bus is recorded, so the session and the check both stop it.
start_private_bus() {
	dbus-daemon --session --nofork --print-address=1 >"$1" 2>/dev/null &
	private_bus_pid=$!
	record_daemon "$private_bus_pid"
	tries=0
	while [ ! -s "$1" ] && [ "$tries" -lt "$bus_wait_tries" ]; do
		sleep 1
		tries=$((tries + 1))
	done
	# Read by the session that started the bus.
	# shellcheck disable=SC2034
	private_bus_address=$(head -n 1 "$1")
}

# Stops everything the session started: the daemon, helpers, the recorded
# daemons.
stop_session() {
	# shellcheck disable=SC2086 # empty pids drop out
	kill ${daemon_pid:-} ${session_helper_pid:-} $session_extra_pids 2>/dev/null || true
	# shellcheck disable=SC2086 # one pid per word
	kill_daemons $session_bus_pids
}

# Call first in a session that starts helpers: from here on, an exit or a
# stop signal stops whatever the session started.
begin_session() {
	trap stop_session EXIT
	trap 'exit 0' TERM INT
}

report() {
	if [ "$1" = ok ]; then
		echo "PASS: $2"
		return 0
	fi
	echo "FAIL: $2 ($3)"
	failures=$((failures + 1))
}

# Prints the pixel at x y of a binary PPM as "r g b".
read_pixel() {
	header=$(head -n "$ppm_header_lines" "$1")
	# Command substitution drops the final newline, so count it back in.
	header_bytes=$(($(printf '%s' "$header" | wc -c) + 1))
	size=$(printf '%s\n' "$header" | sed -n 2p)
	width=${size% *}
	offset=$((header_bytes + ($3 * width + $2) * bytes_per_pixel))
	od -An -tu1 -j "$offset" -N "$bytes_per_pixel" "$1" |
		sed 's/^ *//; s/  */ /g'
}

# Runs inside the rig: starts the daemon, optionally rewrites the config, waits.
# Reads CHECK_LOG, CHECK_CONF and CHECK_REWRITE from the environment. A check
# that started a helper process first puts its pid in session_helper_pid, so
# it is stopped together with the daemon.
daemon_session() {
	begin_session
	"$shell_binary" daemon 2>"$CHECK_LOG" &
	daemon_pid=$!
	if [ -n "$CHECK_REWRITE" ]; then
		sleep "$rewrite_delay_seconds"
		printf '%s\n' "$CHECK_REWRITE" >"$CHECK_CONF.new"
		mv "$CHECK_CONF.new" "$CHECK_CONF"
	fi
	wait "$daemon_pid"
}

# Usage: run_case name initial_config rewrite_text
# Leaves the screenshot in $shot and the daemon log in $log.
run_case() {
	case_dir=$work_dir/$1
	mkdir -p "$case_dir/ryoku"
	shot=$case_dir/shot.ppm
	log=$case_dir/daemon.log
	if [ -n "$2" ]; then
		printf '%s\n' "$2" >"$case_dir/ryoku/shell.conf"
	fi
	XDG_CONFIG_HOME=$case_dir CHECK_LOG=$log CHECK_CONF=$case_dir/ryoku/shell.conf \
		CHECK_REWRITE=$3 CHECK_BUS_PIDS=$work_dir/bus.pids \
		"$script_dir/headless-run.sh" -o "$shot" -w "$settle_seconds" -t "$rig_limit_seconds" \
		-- "$0" --session >"$case_dir/rig.log" 2>&1 || {
		echo "rig failed for case $1" >&2
		tail -n 5 "$case_dir/rig.log" >&2
	}
	kill_recorded_buses
}

expect_pixel() {
	got=$(read_pixel "$shot" "$2" "$3")
	if [ "$got" = "$4" ]; then
		report ok "$1"
	else
		report bad "$1" "got $got, wanted $4"
	fi
}

# Usage: expect_log_lines description pattern count
expect_log_lines() {
	found=$(grep -c "$2" "$log" || true)
	if [ "$found" = "$3" ]; then
		report ok "$1"
	else
		report bad "$1" "found $found lines, wanted $3"
	fi
}

# Starts a check: cleans up on exit and makes the scratch folder.
# Usage: begin_check name
begin_check() {
	trap clean_up EXIT
	# Turn signals into a normal exit so the EXIT trap still cleans up.
	trap 'exit 1' HUP INT TERM
	[ -x "$shell_binary" ] || {
		echo "FAIL: build first with zig build"
		exit 1
	}
	# Inside the repo (`.rt`), never /tmp, so cleanup needs no outside access.
	check_temp_root=${RYOKU_TEMP_ROOT:-$script_dir/../.rt}
	mkdir -p "$check_temp_root"
	work_dir=$(mktemp -d "$check_temp_root/$1.XXXXXX")
}
