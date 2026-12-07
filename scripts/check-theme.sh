#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the generated palette file (`[theme] source = matugen`):
# colours taken from the file, live repaint, explicit roles win, bad or missing
# files keep the colours, and `static` reads nothing.
set -eu

default_rgb='38 36 45'
green_rgb='16 128 64'
blue_rgb='48 96 160'
pinned_rgb='160 48 48'
# Inside the round left end of the left (tags) pill, in the bar's middle row.
pill_probe_x=10
pill_probe_y=18

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# Runs inside the rig: starts the daemon and, when CHECK_COLORS_REWRITE is
# set, replaces the colours file atomically after a short delay.
theme_session() {
	begin_session
	"$shell_binary" daemon 2>"$CHECK_LOG" &
	daemon_pid=$!
	if [ -n "${CHECK_COLORS_REWRITE:-}" ]; then
		sleep "$rewrite_delay_seconds"
		printf '%s\n' "$CHECK_COLORS_REWRITE" >"$CHECK_COLORS.new"
		mv "$CHECK_COLORS.new" "$CHECK_COLORS"
	fi
	wait "$daemon_pid"
}

# Usage: theme_case name source initial_colours rewrite_colours [extra_theme_line]
# An empty initial_colours leaves the file missing; an empty rewrite leaves it alone.
theme_case() {
	case_dir=$work_dir/$1
	mkdir -p "$case_dir/ryoku"
	colors_path=$case_dir/colors.json
	if [ -n "$3" ]; then
		printf '%s\n' "$3" >"$colors_path"
	fi
	printf '[theme]\nsource = %s\ncolors_file = %s\n%s\n' "$2" "$colors_path" "${5:-}" \
		>"$case_dir/ryoku/shell.conf"
	shot=$case_dir/shot.ppm
	log=$case_dir/daemon.log
	XDG_CONFIG_HOME=$case_dir CHECK_LOG=$log CHECK_COLORS=$colors_path CHECK_COLORS_REWRITE=$4 \
		CHECK_BUS_PIDS=$work_dir/bus.pids \
		"$script_dir/headless-run.sh" -o "$shot" -w "$settle_seconds" -t "$rig_limit_seconds" \
		-- "$0" --session >/dev/null 2>&1 ||
		echo "rig failed for case $1" >&2
	kill_recorded_buses
}

expect_pill() {
	expect_pixel "$1" "$pill_probe_x" "$pill_probe_y" "$2"
}

case_from_file() {
	theme_case file matugen '{"surfaceContainer": "#108040", "notARole": "#ffffff"}' ''
	expect_pill "the file's surfaceContainer colours the pill" "$green_rgb"
	expect_log_lines "one role is logged" 'theme: 1 role(s)' 1
}

case_live_change() {
	theme_case live matugen '{"surfaceContainer": "#108040"}' '{"surfaceContainer": "#3060a0"}'
	expect_pill "replacing the file repaints the pill" "$blue_rgb"
}

case_pinned_role() {
	theme_case pinned matugen '{"surfaceContainer": "#108040"}' '{"surfaceContainer": "#3060a0"}' \
		'surface_container = #a03030'
	expect_pill "a role set in [theme] beats the file" "$pinned_rgb"
}

case_invalid_file() {
	theme_case invalid matugen '{"surfaceContainer": "#108040"}' '{"surfaceContainer": "#2040'
	expect_pill "a truncated file keeps the previous colour" "$green_rgb"
	expect_log_lines "a truncated file logs a read failure" 'theme: cannot read' 1
}

case_missing_file() {
	theme_case missing matugen '' ''
	expect_pill "a missing file gives the default colour" "$default_rgb"
	expect_log_lines "a missing file logs a read failure" 'theme: cannot read' 1
}

case_static() {
	theme_case static static '{"surfaceContainer": "#108040"}' '{"surfaceContainer": "#a03030"}'
	expect_pill "source static ignores the file" "$default_rgb"
	expect_log_lines "source static logs nothing about the file" 'theme: ' 0
}

if [ "${1:-}" = --session ]; then
	theme_session
	exit 0
fi

begin_check theme

case_from_file
case_live_change
case_pinned_role
case_invalid_file
case_missing_file
case_static

[ "$failures" -eq 0 ]
