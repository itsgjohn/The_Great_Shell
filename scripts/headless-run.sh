#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Run a Wayland command inside a headless sway and take a screenshot of it.
# The screenshot is a PNG, or a PPM if its name ends in `.ppm`.
set -eu

output_name=HEADLESS-1
output_resolution=1280x720
background_colour='#000000'
# Temporary files stay inside the repo (`.rt`, short so socket paths fit),
# never in /tmp or $HOME.
rig_temp_root=${RYOKU_TEMP_ROOT:-$(cd "$(dirname "$0")/.." && pwd)/.rt}
screenshot=$rig_temp_root/ryoku-headless.png
settle_seconds=2
timeout_seconds=20
# How long a process may ignore the polite stop before `timeout` kills it.
kill_grace_seconds=5
poll_seconds=1
log_tail_lines=20

work_dir=
sway_pid=
command_pid=

usage() {
	echo "Usage: $0 [-o screenshot.png] [-w settle_seconds] [-t timeout_seconds] -- command [args...]" >&2
	exit 2
}

is_whole_number() {
	case $1 in
	'' | *[!0-9]*) return 1 ;;
	*) return 0 ;;
	esac
}

# Stop one background job and collect it, so nothing outlives this script.
stop_process() {
	if [ -n "$1" ]; then
		# Both fail when the process has already ended, which is fine here.
		kill "$1" 2>/dev/null || true
		wait "$1" 2>/dev/null || true
	fi
}

clean_up() {
	# The client goes first, so it does not complain about losing sway.
	stop_process "$command_pid"
	stop_process "$sway_pid"
	if [ -n "$work_dir" ]; then
		rm -rf "$work_dir"
	fi
}

fail_with_sway_log() {
	echo "$1" >&2
	echo "Last $log_tail_lines lines of the sway log:" >&2
	tail -n "$log_tail_lines" "$sway_log" >&2
	exit 1
}

write_sway_config() {
	cat >"$sway_config" <<EOF
xwayland disable
output $output_name resolution $output_resolution
output * bg $background_colour solid_color
default_border none
EOF
}

start_sway() {
	# Without these, sway or the client could attach to an outer session.
	unset WAYLAND_DISPLAY DISPLAY SWAYSOCK
	export XDG_RUNTIME_DIR="$runtime_dir"
	# No GPU or input devices exist here, so render in software without them.
	WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
		timeout -k "$kill_grace_seconds" "$timeout_seconds" \
		sway -c "$sway_config" >"$sway_log" 2>&1 &
	sway_pid=$!
}

# Sets WAYLAND_DISPLAY once sway has created its socket.
wait_for_wayland_socket() {
	waited_seconds=0
	while [ "$waited_seconds" -lt "$timeout_seconds" ]; do
		for path in "$runtime_dir"/wayland-*; do
			# The glob also matches the `.lock` file, which is not a socket.
			if [ -S "$path" ]; then
				export WAYLAND_DISPLAY="${path##*/}"
				return 0
			fi
		done
		# No point waiting for a socket from a sway that has already exited.
		kill -0 "$sway_pid" 2>/dev/null || break
		sleep "$poll_seconds"
		waited_seconds=$((waited_seconds + poll_seconds))
	done
	fail_with_sway_log "sway did not create a Wayland socket"
}

take_screenshot() {
	# PPM is raw pixels, which a script can inspect without an image library.
	case $screenshot in
	*.ppm) screenshot_type=ppm ;;
	*) screenshot_type=png ;;
	esac
	timeout -k "$kill_grace_seconds" "$timeout_seconds" \
		grim -t "$screenshot_type" "$screenshot" ||
		fail_with_sway_log "grim could not take the screenshot"
	[ -s "$screenshot" ] || fail_with_sway_log "the screenshot is empty"
}

while [ $# -gt 0 ]; do
	case $1 in
	-o)
		[ $# -ge 2 ] || usage
		screenshot=$2
		shift 2
		;;
	-w)
		[ $# -ge 2 ] || usage
		is_whole_number "$2" || usage
		settle_seconds=$2
		shift 2
		;;
	-t)
		# A timeout of 0 would switch `timeout` off, so it is rejected.
		[ $# -ge 2 ] || usage
		is_whole_number "$2" || usage
		[ "$2" -gt 0 ] || usage
		timeout_seconds=$2
		shift 2
		;;
	--)
		shift
		break
		;;
	*) usage ;;
	esac
done
[ $# -gt 0 ] || usage

trap clean_up EXIT
# Turn signals into a normal exit so the EXIT trap still cleans up.
trap 'exit 1' HUP INT TERM

# mktemp makes the directory private to this user.
mkdir -p "$rig_temp_root"
work_dir=$(mktemp -d "$rig_temp_root/rig.XXXXXX")
runtime_dir=$work_dir/runtime
sway_config=$work_dir/sway.conf
sway_log=$work_dir/sway.log
# Wayland requires that only the owner can enter the runtime directory.
mkdir -m 700 "$runtime_dir"

write_sway_config
start_sway
wait_for_wayland_socket

timeout -k "$kill_grace_seconds" "$timeout_seconds" "$@" &
command_pid=$!

sleep "$settle_seconds"
# A screenshot of an empty desktop can look like success, so say if the
# command is already gone.
kill -0 "$command_pid" 2>/dev/null ||
	echo "Warning: the command ended before the screenshot" >&2

take_screenshot
echo "$screenshot"
