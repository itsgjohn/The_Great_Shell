#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the session files (session/*.conf, *.service, runit/*/run)
# and `ryoku-shell install-session`. Install cases: by default only the Mango
# snippet is written (it starts the daemon with exec_once), --systemd adds the
# unit, --runit adds the runit run script (executable, shellcheck-clean), a
# second run changes nothing, an edited file is kept without --force and
# replaced with it, and the unit passes `systemd-analyze verify` (skipped when
# that tool cannot run here).
# Daemon cases: the daemon is started the way the unit's ExecStart line starts
# it, and again the way the runit run script starts it (the home folder points
# at a scratch folder holding the binary); it loads the ryoku preset, answers
# `ping`, runs three commands taken from the keybind snippet (launcher toggle,
# volume up on a private PipeWire, lock with a test PAM folder) and exits 0
# soon after SIGTERM.
set -eu

# A SIGTERM must end the daemon within this many seconds.
stop_limit_seconds=5
start_wait_seconds=6
step_seconds=1
sound_start_seconds=1
session_settle_seconds=30
session_limit_seconds=60
verify_limit_seconds=20

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# Usage: expect_file_has file description pattern
expect_file_has() {
	if grep -q -- "$3" "$1" 2>/dev/null; then
		report ok "$2"
	else
		report bad "$2" "no line of \"$3\" in $1"
	fi
}

# Usage: expect_status description file wanted
expect_status() {
	if [ "$(cat "$2" 2>/dev/null)" = "$3" ]; then
		report ok "$1"
	else
		report bad "$1" "status $(cat "$2" 2>/dev/null || echo missing), wanted $3"
	fi
}

# Usage: install_session args...  (output in install.out, status in install.status)
install_session() {
	status=0
	XDG_CONFIG_HOME=$install_dir "$shell_binary" install-session "$@" >"$work_dir/install.out" 2>&1 || status=$?
	echo "$status" >"$work_dir/install.status"
}

case_install() {
	install_dir=$work_dir/config
	mango_file=$install_dir/mango/ryoku-shell.conf
	unit_file=$install_dir/systemd/user/ryoku-shell.service
	runit_file=$install_dir/ryoku/runit/ryoku-shell/run
	shipped_mango=$script_dir/../session/mango-ryoku-shell.conf
	shipped_unit=$script_dir/../session/ryoku-shell.service
	shipped_runit=$script_dir/../session/runit/ryoku-shell/run

	install_session
	expect_status "install-session succeeds" "$work_dir/install.status" 0
	if cmp -s "$mango_file" "$shipped_mango"; then
		report ok "the Mango snippet is written as shipped"
	else
		report bad "the Mango snippet is written as shipped" "files differ"
	fi
	expect_file_has "$mango_file" "the snippet starts the daemon with exec_once by default" '^exec_once=ryoku-shell daemon$'
	if [ -e "$unit_file" ] || [ -e "$runit_file" ]; then
		report bad "by default only the Mango snippet is written" "a service file exists"
	else
		report ok "by default only the Mango snippet is written"
	fi
	expect_file_has "$work_dir/install.out" "it prints the source line" '^  source='
	if grep -q 'systemctl' "$work_dir/install.out"; then
		report bad "the default output does not mention systemctl" "found systemctl"
	else
		report ok "the default output does not mention systemctl"
	fi

	install_session --systemd
	expect_status "--systemd succeeds" "$work_dir/install.status" 0
	if cmp -s "$unit_file" "$shipped_unit"; then
		report ok "--systemd writes the unit as shipped"
	else
		report bad "--systemd writes the unit as shipped" "files differ"
	fi
	expect_file_has "$work_dir/install.out" "--systemd prints the enable command" 'systemctl --user enable'

	install_session --runit
	expect_status "--runit succeeds" "$work_dir/install.status" 0
	if cmp -s "$runit_file" "$shipped_runit"; then
		report ok "--runit writes the run script as shipped"
	else
		report bad "--runit writes the run script as shipped" "files differ"
	fi
	if [ -x "$runit_file" ]; then
		report ok "the run script is executable"
	else
		report bad "the run script is executable" "no execute bit"
	fi
	expect_file_has "$work_dir/install.out" "--runit prints the linking note" 'runsvdir\|service'
	if grep -q 'systemctl' "$work_dir/install.out"; then
		report bad "--runit alone does not mention systemctl" "found systemctl"
	else
		report ok "--runit alone does not mention systemctl"
	fi
	if shellcheck -x "$runit_file" >"$work_dir/shellcheck.out" 2>&1; then
		report ok "the run script passes shellcheck"
	else
		report bad "the run script passes shellcheck" "$(head -n 2 "$work_dir/shellcheck.out")"
	fi

	install_session --systemd --runit
	expect_status "a second run succeeds" "$work_dir/install.status" 0
	if [ "$(grep -c '^unchanged' "$work_dir/install.out")" = 3 ]; then
		report ok "a second run leaves all three files unchanged"
	else
		report bad "a second run leaves all three files unchanged" "$(head -n 3 "$work_dir/install.out")"
	fi

	echo '# edited by the user' >>"$mango_file"
	install_session
	expect_status "an edited file makes install-session fail" "$work_dir/install.status" 1
	expect_file_has "$work_dir/install.out" "it says the file was changed and names --force" '\-\-force'
	expect_file_has "$mango_file" "the edit is kept without --force" 'edited by the user'
	install_session --force
	expect_status "--force succeeds" "$work_dir/install.status" 0
	if cmp -s "$mango_file" "$shipped_mango"; then
		report ok "--force restores the shipped snippet"
	else
		report bad "--force restores the shipped snippet" "files differ"
	fi

	install_session --print
	expect_file_has "$work_dir/install.out" "--print shows the binds" '^bind='
	if grep -q '^ExecStart=' "$work_dir/install.out"; then
		report bad "--print alone does not show the unit" "found ExecStart"
	else
		report ok "--print alone does not show the unit"
	fi
	install_session --print --systemd --runit
	expect_file_has "$work_dir/install.out" "--print --systemd shows the unit" '^ExecStart='
	expect_file_has "$work_dir/install.out" "--print --runit shows the run script" '^exec .*daemon'
}

case_verify() {
	if ! command -v systemd-analyze >/dev/null 2>&1; then
		echo "SKIP: systemd-analyze is not installed"
		return 0
	fi
	# The unit's ExecStart must exist for verify, so point it at a copy that
	# uses the real binary; the other lines stay as shipped.
	verify_dir=$work_dir/verify
	mkdir -p "$verify_dir"
	sed "s|^ExecStart=.*|ExecStart=$shell_binary daemon|" "$unit_file" >"$verify_dir/ryoku-shell.service"
	status=0
	timeout "$verify_limit_seconds" systemd-analyze verify --user "$verify_dir/ryoku-shell.service" \
		>"$verify_dir/verify.out" 2>&1 || status=$?
	if [ "$status" = 0 ]; then
		report ok "systemd-analyze verify accepts the unit"
	elif grep -qi 'connect\|bus\|not supported\|permission\|no such device\|initialize manager' "$verify_dir/verify.out"; then
		echo "SKIP: systemd-analyze cannot run here ($(head -n 1 "$verify_dir/verify.out" | cut -c1-80))"
	else
		report bad "systemd-analyze verify accepts the unit" "$(head -n 2 "$verify_dir/verify.out" | cut -c1-100)"
	fi
}

# Starts a private PipeWire with one null sink, then WirePlumber.
start_sound_server() {
	sound_config=$CHECK_DIR/sound-config
	mkdir -p "$sound_config/pipewire/pipewire.conf.d" "$CHECK_DIR/sound-state"
	cat >"$sound_config/pipewire/pipewire.conf.d/null-sink.conf" <<'CONF'
context.objects = [
    { factory = adapter
        args = {
            factory.name     = support.null-audio-sink
            node.name        = "ryoku-test-sink"
            node.description = "Ryoku test sink"
            media.class      = Audio/Sink
            audio.position   = [ FL FR ]
            object.linger    = true
        }
    }
]
CONF
	PIPEWIRE_RUNTIME_DIR=$CHECK_DIR/pipewire-run
	mkdir -p "$PIPEWIRE_RUNTIME_DIR"
	chmod 700 "$PIPEWIRE_RUNTIME_DIR"
	export PIPEWIRE_RUNTIME_DIR
	XDG_CONFIG_HOME=$sound_config pipewire >"$CHECK_DIR/pipewire.log" 2>&1 &
	record_daemon $!
	sleep "$sound_start_seconds"
	XDG_CONFIG_HOME=$sound_config XDG_STATE_HOME=$CHECK_DIR/sound-state \
		wireplumber >"$CHECK_DIR/wireplumber.log" 2>&1 &
	record_daemon $!
	sleep "$sound_start_seconds"
}

# Usage: bind_command verb words...  -> the spawn command of the first bind
# line that runs `ryoku-shell verb words`, with our binary in its place.
bind_command() {
	bound=$(grep "^bind.*,spawn,ryoku-shell $*\$" "$snippet" | head -n 1)
	bound=${bound#*,spawn,ryoku-shell }
	echo "$bound"
}

# Runs one bound command through the client: output to name.txt, status to
# name.status.
# Usage: run_bound name words...
run_bound() {
	bound_name=$1
	shift
	words=$(bind_command "$@")
	status=0
	if [ -z "$words" ]; then
		echo "no bind runs: $*" >"$CHECK_DIR/$bound_name.txt"
		status=99
	else
		# shellcheck disable=SC2086 # the bind's words are separate arguments
		"$shell_binary" $words >"$CHECK_DIR/$bound_name.txt" 2>&1 || status=$?
	fi
	echo "$status" >"$CHECK_DIR/$bound_name.status"
	sleep "$step_seconds"
}

# Sends `ping` the way a client would: output to ping.txt, status to ping.status.
run_ping() {
	status=0
	"$shell_binary" ping >"$CHECK_DIR/ping.txt" 2>&1 || status=$?
	echo "$status" >"$CHECK_DIR/ping.status"
}

# Waits until the daemon process is gone; prints the seconds it took, or
# "timeout".
wait_for_exit() {
	waited=0
	while [ -d "/proc/$daemon_pid" ] && [ "$waited" -lt "$stop_limit_seconds" ]; do
		sleep 1
		waited=$((waited + 1))
	done
	if [ -d "/proc/$daemon_pid" ]; then
		echo timeout
	else
		echo "$waited"
	fi
}

# Background part of the daemon session.
daemon_actions() {
	sleep "$start_wait_seconds"
	run_ping
	run_bound launcher launcher toggle
	run_bound volume volume up
	run_bound lock lock
	kill -TERM "$daemon_pid"
	wait_for_exit >"$CHECK_DIR/stop-seconds.txt"
	echo finished >"$CHECK_DIR/actions-done"
}

# Runs inside the rig: the sound server, then the daemon started the way the
# unit starts it, with the actions next to it.
daemon_session() {
	begin_session
	start_sound_server
	if [ "$CHECK_START" = runit ]; then
		# runit runs the script itself; HOME is how the script finds the binary.
		exec_line="env HOME=$CHECK_HOME $CHECK_RUNIT"
	else
		# The unit's line, with %h (the home folder) replaced by the scratch home.
		exec_line=$(sed -n 's/^ExecStart=//p' "$unit_file")
		exec_line=$(printf '%s' "$exec_line" | sed "s|%h|$CHECK_HOME|g")
	fi
	sh -c "exec $exec_line" >"$CHECK_LOG" 2>&1 &
	daemon_pid=$!
	daemon_actions &
	session_helper_pid=$!
	status=0
	wait "$daemon_pid" || status=$?
	echo "$status" >"$CHECK_DIR/daemon.status"
	# The actions finish writing their results after the daemon is gone.
	wait "$session_helper_pid" 2>/dev/null || true
}

if [ "${1:-}" = --session ]; then
	snippet=$CHECK_SNIPPET
	unit_file=$CHECK_UNIT
	daemon_session
	exit 0
fi

# Runs the daemon case in the rig and checks it.
# Usage: run_daemon_case start_mode   (unit or runit)
run_daemon_case() {
	start_mode=$1
	CHECK_DIR=$work_dir/daemon-extra-$start_mode
	mkdir -p "$CHECK_DIR"
	log=$work_dir/daemon-$start_mode.log
	XDG_CONFIG_HOME=$work_dir/daemon XDG_CACHE_HOME=$work_dir/daemon/cache XDG_STATE_HOME=$work_dir/daemon/state \
		CHECK_HOME=$CHECK_HOME CHECK_DIR=$CHECK_DIR CHECK_LOG=$log CHECK_BUS_PIDS=$work_dir/bus.pids \
		CHECK_SNIPPET=$mango_file CHECK_UNIT=$unit_file CHECK_START=$start_mode CHECK_RUNIT=$runit_file \
		"$script_dir/headless-run.sh" -w "$session_settle_seconds" -t "$session_limit_seconds" \
		-- "$0" --session >"$work_dir/rig.log" 2>&1 || {
		echo "rig failed" >&2
		tail -n 5 "$work_dir/rig.log" >&2
	}
	kill_recorded_buses

	expect_file_has "$CHECK_DIR/actions-done" "[$start_mode] every step ran inside the rig" finished
	expect_file_has "$log" "[$start_mode] the daemon comes up with the ryoku preset" 'bar: shown on 1 output'
	expect_status "[$start_mode] ping is answered" "$CHECK_DIR/ping.status" 0
	expect_status "[$start_mode] launcher toggle (SUPER+space) is answered" "$CHECK_DIR/launcher.status" 0
	expect_file_has "$log" "[$start_mode] the launcher bind opens the launcher" 'launcher: open'
	expect_file_has "$log" "[$start_mode] the volume bind reaches the audio module" 'audio: command volume'
	expect_file_has "$log" "[$start_mode] the lock bind locks the screen" 'lock: locked'
	expect_status "[$start_mode] volume up (media key) is answered" "$CHECK_DIR/volume.status" 0
	expect_status "[$start_mode] lock (SUPER+l) is answered" "$CHECK_DIR/lock.status" 0
	seconds=$(cat "$CHECK_DIR/stop-seconds.txt" 2>/dev/null || echo missing)
	case $seconds in
	'' | missing | timeout | *[!0-9]*) report bad "[$start_mode] SIGTERM stops the daemon within ${stop_limit_seconds}s" "got $seconds" ;;
	*) report ok "[$start_mode] SIGTERM stops the daemon within ${stop_limit_seconds}s (took ${seconds}s)" ;;
	esac
	expect_status "[$start_mode] the daemon exits 0 on SIGTERM" "$CHECK_DIR/daemon.status" 0
}

begin_check session
case_install
case_verify

# The daemon cases: a scratch home holding the binary where the unit and the
# run script expect it.
CHECK_HOME=$work_dir/home
mkdir -p "$CHECK_HOME/.local/bin" "$work_dir/daemon/ryoku"
cp -f "$shell_binary" "$CHECK_HOME/.local/bin/ryoku-shell"
sh "$script_dir/lock/make-test-pam.sh" "$work_dir/pam"
# The ryoku preset, with the lock screen pointed at the test PAM folder.
sed "s|^pam_config_dir =.*|pam_config_dir = $work_dir/pam|" "$script_dir/../presets/ryoku.conf" \
	>"$work_dir/daemon/ryoku/shell.conf"
run_daemon_case unit
run_daemon_case runit

[ "$failures" -eq 0 ]
