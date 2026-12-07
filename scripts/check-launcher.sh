#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the app launcher, with scratch desktop files (in a
# scratch XDG_DATA_DIRS), a scratch XDG_STATE_HOME for the use counts and a
# stub terminal on PATH. Keys are typed with wtype, clicks made with
# virtual-pointer.
#
# Main case: `launcher show` opens with 3 apps (a NoDisplay one and an
# OnlyShowIn=GNOME one are left out) and draws the panel; typing "mark"
# leaves two rows; Down + Enter launches Marker Tool (its marker file
# appears); the use count is saved and Marker Tool ranks first on the next
# open, where Enter launches it again; Escape closes; a click on a row
# launches that row's app; a click on the backdrop closes; "2+3*4" gives
# 14; a Terminal=true app runs through the stub terminal.
# Animation case: the launcher fades in. Disabled case: the verbs reply
# `disabled`, nothing is drawn or logged.
set -eu

# Panel colour ([theme] surface_container) as "r g b".
card_rgb='38 36 45'
# The panel is 560 wide, centred on the 1280x720 output: x 360-919, from
# y 180. Field: 16 padding + 44; rows start at y 248, 44 high, 4 apart.
# With 3 rows the panel ends at y 404, with 2 rows at y 356. This point is
# in the panel's left padding below the second row.
probe_x=370
probe_y=380
# Selected row colour ([theme] surface_container_highest), and a point in
# the first row's left padding, left of its icon.
selected_rgb='75 78 85'
row_probe_x=380
row_probe_y=270
# Middle of the second row, and a point on the backdrop.
second_row_x=640
second_row_y=318
outside_x=100
outside_y=600
output_width=1280
output_height=720

start_wait_seconds=3
step_seconds=1
# wtype makes a new virtual keyboard each run; the shell binds it first.
wtype_wait_ms=300
main_settle_seconds=40
short_settle_seconds=10
rig_limit_seconds_main=70

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
virtual_pointer_binary=$script_dir/../zig-out/bin/virtual-pointer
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

# Usage: open_launcher  (shows it and waits until it is drawn)
open_launcher() {
	shell_command launcher show >/dev/null
	sleep "$step_seconds"
}

# Usage: write_app file-id name exec [extra-line]
write_app() {
	{
		printf '[Desktop Entry]\nType=Application\nName=%s\nExec=%s\n' "$2" "$3"
		if [ -n "${4:-}" ]; then printf '%s\n' "$4"; fi
	} >"$CHECK_DIR/data/applications/$1.desktop"
}

# The scratch apps and the stub terminal, which records its arguments.
make_apps() {
	mkdir -p "$CHECK_DIR/data/applications" "$CHECK_DIR/home-data" "$CHECK_DIR/state" "$CHECK_DIR/bin"
	write_app marker 'Marker Tool' "sh -c \"touch $CHECK_DIR/marker-ran\"" 'GenericName=Test Marker'
	write_app alpha 'Mark Alpha' "sh -c \"touch $CHECK_DIR/alpha-ran\""
	write_app term 'Term App' 'termtool --flag %U' 'Terminal=true'
	write_app hidden 'Mark Hidden' "sh -c \"touch $CHECK_DIR/hidden-ran\"" 'NoDisplay=true'
	write_app gnome 'Mark Gnome' "sh -c \"touch $CHECK_DIR/gnome-ran\"" 'OnlyShowIn=GNOME;'
	printf '#!/bin/sh\nprintf "%%s\\n" "$*" >"%s/terminal-ran"\n' "$CHECK_DIR" >"$CHECK_DIR/bin/stubterm"
	chmod +x "$CHECK_DIR/bin/stubterm"
}

# Runs inside the rig: the scratch environment, then the case's actions
# next to the daemon.
launcher_session() {
	begin_session
	XDG_DATA_HOME=$CHECK_DIR/home-data
	XDG_DATA_DIRS=$CHECK_DIR/data
	XDG_STATE_HOME=$CHECK_DIR/state
	XDG_CURRENT_DESKTOP=ryoku
	PATH=$CHECK_DIR/bin:$PATH
	export XDG_DATA_HOME XDG_DATA_DIRS XDG_STATE_HOME XDG_CURRENT_DESKTOP PATH
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

main_actions() {
	sleep "$start_wait_seconds"
	shell_command launcher show >"$CHECK_DIR/show-reply.txt"
	sleep "$step_seconds"
	shoot opened
	type_keys mark
	shoot filtered
	type_keys -k Down -k Return
	shoot launched
	# Marker Tool now has a use, so it is the first row of an empty search.
	shell_command launcher toggle >/dev/null
	sleep "$step_seconds"
	type_keys -k Return
	open_launcher
	type_keys -k Escape
	shoot escaped
	# Rows now: Marker Tool (2 uses), then Mark Alpha, Term App by name.
	open_launcher
	click "$second_row_x" "$second_row_y"
	open_launcher
	click "$outside_x" "$outside_y"
	shoot outside
	open_launcher
	type_keys '2+3*4'
	shoot calc
	type_keys -k Return
	open_launcher
	type_keys term
	type_keys -k Return
	# A plain "ok" prints nothing, so record the exit status instead.
	if "$shell_binary" launcher hide 2>/dev/null; then
		echo hidden >"$CHECK_DIR/hide-reply.txt"
	fi
	echo finished >"$CHECK_DIR/actions-done"
}

single_actions() {
	sleep "$start_wait_seconds"
	shell_command launcher show >"$CHECK_DIR/show-reply.txt"
	shell_command launcher toggle >"$CHECK_DIR/toggle-reply.txt"
	shell_command launcher toggle >/dev/null
	sleep "$step_seconds"
	shoot single
}

# Usage: run_launcher_case name config actions settle_seconds
run_launcher_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	make_apps
	CHECK_ACTIONS=$3
	settle_seconds=$4
	export CHECK_DIR CHECK_ACTIONS
	run_case "$1" "$2" ''
}

# Usage: config_for enabled animation_enabled
config_for() {
	printf '[theme]\nicon_font = Material Icons\n[launcher]\nenabled = %s\nterminal = stubterm\n[animation]\nenabled = %s\n' "$1" "$2"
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

# Usage: expect_exists file description
expect_exists() {
	if [ -e "$1" ]; then
		report ok "$2"
	else
		report bad "$2" "$1 is missing"
	fi
}

# Usage: expect_missing file description
expect_missing() {
	if [ -e "$1" ]; then
		report bad "$2" "$1 exists"
	else
		report ok "$2"
	fi
}

case_main() {
	rig_limit_seconds=$rig_limit_seconds_main
	run_launcher_case main "$(config_for true false)" main_actions "$main_settle_seconds"
	expect_exists "$CHECK_DIR/actions-done" "every step ran inside the rig"
	expect_log_lines "show opens with the listed apps only" 'launcher: open (3 apps)$' 7
	expect_pixel_in "$CHECK_DIR/opened.ppm" "the panel is drawn with three rows" "$probe_x" "$probe_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/filtered.ppm" "typing mark leaves two rows" "$probe_x" "$probe_y" "$card_rgb"
	expect_log_lines "Down and Enter, then Enter on the top row, launch Marker Tool" 'launcher: launch marker.desktop$' 2
	expect_exists "$CHECK_DIR/marker-ran" "Marker Tool ran"
	expect_other_pixel_in "$CHECK_DIR/launched.ppm" "launching closes the panel" "$probe_x" "$probe_y" "$card_rgb"
	expect_file_has "$CHECK_DIR/state/ryoku/launcher-usage" "the use counts are saved" "$(printf '^2\tmarker.desktop$')"
	expect_other_pixel_in "$CHECK_DIR/escaped.ppm" "Escape closes the panel" "$probe_x" "$probe_y" "$card_rgb"
	expect_log_lines "a click on the second row launches Mark Alpha" 'launcher: launch alpha.desktop$' 1
	expect_exists "$CHECK_DIR/alpha-ran" "Mark Alpha ran"
	expect_other_pixel_in "$CHECK_DIR/outside.ppm" "a click on the backdrop closes" "$probe_x" "$probe_y" "$card_rgb"
	expect_log_lines "the calculator answers 2+3*4" 'launcher: calc 2+3\*4 = 14$' 1
	expect_pixel_in "$CHECK_DIR/calc.ppm" "the answer is the one selected row" "$row_probe_x" "$row_probe_y" "$selected_rgb"
	expect_other_pixel_in "$CHECK_DIR/calc.ppm" "no app matches the sum" "$probe_x" "$probe_y" "$card_rgb"
	expect_log_lines "the terminal app is launched" 'launcher: launch term.desktop$' 1
	expect_file_has "$CHECK_DIR/terminal-ran" "it runs through the configured terminal" '^-e termtool --flag$'
	expect_log_lines "every open is closed once" 'launcher: closed$' 7
	expect_file_has "$CHECK_DIR/hide-reply.txt" "hide on a closed launcher is fine" '^hidden$'
	expect_missing "$CHECK_DIR/hidden-ran" "the NoDisplay app never ran"
	expect_log_lines "without animation no frames are asked" 'anim: start launcher in$' 0
}

case_animation() {
	run_launcher_case animation "$(config_for true true)" single_actions "$short_settle_seconds"
	expect_log_lines "with animation on the launcher fades in" 'anim: start launcher in$' 2
	expect_pixel_in "$CHECK_DIR/single.ppm" "the animated panel settles in place" "$probe_x" "$probe_y" "$card_rgb"
}

case_disabled() {
	run_launcher_case disabled "$(config_for false false)" single_actions "$short_settle_seconds"
	expect_file_has "$CHECK_DIR/show-reply.txt" "show replies disabled" '^disabled$'
	expect_file_has "$CHECK_DIR/toggle-reply.txt" "toggle replies disabled" '^disabled$'
	expect_log_lines "enabled = false logs nothing" 'launcher: ' 0
	expect_other_pixel_in "$CHECK_DIR/single.ppm" "enabled = false draws no panel" "$probe_x" "$probe_y" "$card_rgb"
}

if [ "${1:-}" = --session ]; then
	launcher_session
	exit 0
fi

begin_check launcher
[ -x "$virtual_pointer_binary" ] || {
	echo "FAIL: build $virtual_pointer_binary first (zig build virtual-pointer)"
	exit 1
}
command -v wtype >/dev/null 2>&1 || {
	echo "SKIP: wtype is not installed"
	exit 0
}

case_main
case_animation
case_disabled

[ "$failures" -eq 0 ]
