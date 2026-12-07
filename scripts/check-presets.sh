#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the shipped presets (presets/minimal.conf, ryoku.conf) and
# `ryoku-shell preset`. Cases: minimal loads without warnings and draws the
# same pixels as no config file; ryoku loads without warnings with the fakes
# it needs (private bus with NetworkManager, BlueZ, UPower, an MPRIS player,
# a polkit authority, the fake Mango, a private PipeWire) and every surface
# logs that it came up; `preset apply` writes the file and a backup, the
# running daemon reloads between presets without leaking fds, and a bad
# name fails with a message.
set -eu

# Ryoku must change at least this many bytes of the screenshot compared with
# minimal (the music pill, the desktop clock, the wallpaper).
min_changed_bytes=3000

ryoku_settle_seconds=10
ryoku_limit_seconds=40
switch_settle_seconds=22
switch_limit_seconds=60
step_seconds=3
# Fds a reload may add or drop before it counts as a leak.
fd_slack=2


script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
presets_dir=$script_dir/../presets
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"
# shellcheck source=scripts/preset-fakes.sh
. "$script_dir/preset-fakes.sh"

# Open fds of the daemon, counted from /proc.
daemon_fd_count() {
	for comm_file in /proc/[0-9]*/comm; do
		[ "$(cat "$comm_file" 2>/dev/null)" = ryoku-shell ] || continue
		process_dir=${comm_file%/comm}
		# The client (`preset apply`) is short-lived; the daemon has a socket lock.
		find "$process_dir/fd" -mindepth 1 2>/dev/null | wc -l
		return
	done
	echo 0
}

# Background part of the switch session: apply presets one after another and
# record shots and fd counts.
switch_actions() {
	sleep "$step_seconds"
	daemon_fd_count >"$CHECK_DIR/fds.minimal"
	"$shell_binary" preset apply ryoku >"$CHECK_DIR/apply1.out" 2>&1 || true
	sleep "$step_seconds"
	grim -t ppm "$CHECK_DIR/ryoku.ppm"
	daemon_fd_count >"$CHECK_DIR/fds.ryoku"
	"$shell_binary" preset apply minimal >"$CHECK_DIR/apply2.out" 2>&1 || true
	sleep "$step_seconds"
	grim -t ppm "$CHECK_DIR/back.ppm"
	daemon_fd_count >"$CHECK_DIR/fds.back"
	"$shell_binary" preset apply ryoku >"$CHECK_DIR/apply3.out" 2>&1 || true
	sleep "$step_seconds"
	daemon_fd_count >"$CHECK_DIR/fds.again"
	"$shell_binary" preset apply nope >"$CHECK_DIR/apply_bad.out" 2>&1 || echo "status $?" >>"$CHECK_DIR/apply_bad.out"
}

# Runs inside the rig: the fakes when CHECK_FAKES is yes, then the daemon.
preset_session() {
	begin_session
	if [ "${CHECK_FAKES:-}" = yes ]; then
		start_fakes
	fi
	if [ -n "${CHECK_ACTIONS:-}" ]; then
		"$CHECK_ACTIONS" &
		session_helper_pid=$!
	fi
	daemon_session
}

# Usage: run_preset_case name conf_file_or_empty actions settle limit
run_preset_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR" "$work_dir/$1/ryoku"
	if [ -n "$2" ]; then
		cp -f "$2" "$work_dir/$1/ryoku/shell.conf"
	fi
	shot=$work_dir/$1/shot.ppm
	log=$work_dir/$1/daemon.log
	XDG_CONFIG_HOME=$work_dir/$1 XDG_CACHE_HOME=$work_dir/$1/cache XDG_STATE_HOME=$work_dir/$1/state CHECK_DIR=$CHECK_DIR CHECK_LOG=$log \
		CHECK_CONF=$work_dir/$1/ryoku/shell.conf CHECK_REWRITE="" CHECK_FAKES=${CHECK_FAKES:-} \
		CHECK_ACTIONS=${3:-} CHECK_BUS_PIDS=$work_dir/bus.pids \
		"$script_dir/headless-run.sh" -o "$shot" -w "$4" -t "$5" \
		-- "$0" --session >"$work_dir/$1/rig.log" 2>&1 || {
		echo "rig failed for case $1" >&2
		tail -n 5 "$work_dir/$1/rig.log" >&2
	}
	kill_recorded_buses
}

if [ "${1:-}" = --session ]; then
	preset_session
	exit 0
fi


# Usage: expect_no_config_warnings description
# Environment warnings (the icon font and the matugen cache, which this
# container lacks) are fine; a config warning or error is not.
expect_no_config_warnings() {
	found=$(grep -c '^\(warning\|error\).*config:' "$log" || true)
	if [ "$found" = 0 ]; then
		report ok "$1"
	else
		report bad "$1" "$found config warnings: $(grep 'config' "$log" | head -n 2 | cut -c1-100)"
	fi
}

# Usage: expect_log description pattern
expect_log() {
	if grep -q "$2" "$log"; then
		report ok "$1"
	else
		report bad "$1" "no \"$2\" in the log"
	fi
}

case_minimal() {
	CHECK_FAKES=no
	run_preset_case plain '' '' "$settle_seconds" "$rig_limit_seconds"
	plain_shot=$shot
	run_preset_case minimal "$presets_dir/minimal.conf" '' "$settle_seconds" "$rig_limit_seconds"
	expect_no_config_warnings "minimal loads without config warnings"
	# Without a Mango the shell warns once that tags and title stay empty; that
	# is the container, not the preset.
	other_warnings=$(grep '^warning' "$log" | grep -vc 'MANGO_INSTANCE_SIGNATURE' || true)
	if [ "$other_warnings" = 0 ]; then
		report ok "minimal logs no other warnings"
	else
		report bad "minimal logs no other warnings" "$other_warnings found"
	fi
	if cmp -s "$plain_shot" "$shot"; then
		report ok "minimal draws the same pixels as no config"
	else
		report bad "minimal draws the same pixels as no config" "screenshots differ"
	fi
	minimal_shot=$shot
}

case_ryoku() {
	CHECK_FAKES=yes
	run_preset_case ryoku "$presets_dir/ryoku.conf" '' "$ryoku_settle_seconds" "$ryoku_limit_seconds"
	expect_no_config_warnings "ryoku loads without config warnings"
	expect_log "the bar is up" 'bar: shown on 1 output'
	expect_log "the tray serves" 'tray: serving'
	expect_log "battery module reads UPower" 'battery: 100%'
	expect_log "network module reads NetworkManager" 'network: wifi 90%'
	expect_log "bluetooth module reads BlueZ" 'bluetooth: on'
	expect_log "audio module reads PipeWire" 'audio: 100%'
	expect_log "music module sees the player" 'music: playing'
	expect_log "notifications are served" 'notifications: serving'
	expect_log "the keyring prompter serves" 'keyring: prompter serving'
	expect_log "the polkit agent registers" 'polkit: '
	expect_log "the clipboard follows the selection" 'clipboard: following'
	expect_log "the dock is up" 'dock: [0-9]* item'
	expect_log "the desktop clock is up" 'desktop_clock: digital'
	expect_log "the wallpaper is drawn" 'wallpaper: solid'
	expect_log "Mango tags arrive" 'mango: 1 monitor'
	expect_file_has_text "$CHECK_DIR/polkit.log" "the fake polkitd saw the agent" 'refused'
	changed=$(cmp -l "$minimal_shot" "$shot" | wc -l)
	if [ "$changed" -ge "$min_changed_bytes" ]; then
		report ok "the ryoku look differs from minimal ($changed bytes)"
	else
		report bad "the ryoku look differs from minimal" "only $changed bytes differ"
	fi
}

# Usage: expect_file_has_text file description pattern
expect_file_has_text() {
	if grep -q "$3" "$1" 2>/dev/null; then
		report ok "$2"
	else
		report bad "$2" "no \"$3\" in $1"
	fi
}

# Usage: expect_fd_close description file_a file_b
expect_fd_close() {
	before=$(cat "$2" 2>/dev/null || echo 0)
	after=$(cat "$3" 2>/dev/null || echo 0)
	difference=$((after - before))
	[ "$difference" -ge 0 ] || difference=$((0 - difference))
	if [ "$before" -gt 0 ] && [ "$difference" -le "$fd_slack" ]; then
		report ok "$1 ($before -> $after fds)"
	else
		report bad "$1" "$before -> $after fds"
	fi
}

case_switch() {
	CHECK_FAKES=yes
	run_preset_case switch "$presets_dir/minimal.conf" switch_actions "$switch_settle_seconds" "$switch_limit_seconds"
	conf_dir=$work_dir/switch/ryoku
	expect_file_has_text "$CHECK_DIR/apply1.out" "apply names the file it wrote" 'shell.conf'
	if cmp -s "$conf_dir/shell.conf" "$presets_dir/ryoku.conf"; then
		report ok "the last apply left ryoku.conf in place"
	else
		report bad "the last apply left ryoku.conf in place" "files differ"
	fi
	backups=0
	for backup_file in "$conf_dir"/shell.conf.bak-*; do
		[ -e "$backup_file" ] && backups=$((backups + 1))
	done
	if [ "$backups" = 3 ]; then
		report ok "each apply kept a backup"
	else
		report bad "each apply kept a backup" "$backups backups, wanted 3"
	fi
	expect_log "ryoku came up live" 'desktop_clock: digital'
	changed=$(cmp -l "$CHECK_DIR/ryoku.ppm" "$CHECK_DIR/back.ppm" | wc -l)
	if [ "$changed" -ge "$min_changed_bytes" ]; then
		report ok "switching to minimal redraws the screen"
	else
		report bad "switching to minimal redraws the screen" "only $changed bytes differ"
	fi
	expect_fd_close "going back to minimal leaks no fds" "$CHECK_DIR/fds.minimal" "$CHECK_DIR/fds.back"
	expect_fd_close "going to ryoku twice leaks no fds" "$CHECK_DIR/fds.ryoku" "$CHECK_DIR/fds.again"
	expect_file_has_text "$CHECK_DIR/apply_bad.out" "apply of an unknown name fails with a message" 'nope'
	expect_file_has_text "$CHECK_DIR/apply_bad.out" "apply of an unknown name exits non-zero" 'status [1-9]'
}

begin_check presets
case_minimal
case_ryoku
case_switch

[ "$failures" -eq 0 ]
