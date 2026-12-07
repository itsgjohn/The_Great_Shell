#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the volume and brightness on-screen display, on a private
# bus (standing in for the system bus) with fake-logind, a fake backlight
# folder and a private PipeWire.
#
# Main case (enabled, bottom): a brightness change made before the startup
# grace ends shows nothing; `brightness set 40` shows the panel at the bottom
# centre and it hides after timeout_ms; writing the fake brightness file
# directly (an outside change) shows it too; `wpctl set-volume` and
# `volume mute` show the volume panel.
# Animation case: the panel fades in. Disabled case: the verbs still reply
# and change things, but nothing is shown or logged.
# Not checked: that a click on the panel reaches the window below (there is
# no window below the panel in the rig to click on).
set -eu

# Card colour ([theme] surface_container) as "r g b".
card_rgb='38 36 45'
# The panel is 280x56, centred on the 1280x720 output, 48 px above the
# bottom edge: x 500-779, y 616-671. This point is in its left padding.
probe_x=510
probe_y=644
# Fake backlight: raw 0-255, so 40 % is 102 and raw 200 is 78 %.
backlight_name=fake0
backlight_max=255
backlight_start=128
outside_raw=200
raw_for_40=102
osd_timeout_ms=1500
reload_timeout_ms=10000

start_wait_seconds=3
step_seconds=1
# Longer than timeout_ms (1500), so the panel has hidden by then.
hide_wait_seconds=2
# A change this early is inside the 700 ms startup grace.
grace_write_delay=0.4
fake_start_seconds=1
sound_start_seconds=1
wpctl_limit_seconds=5
main_settle_seconds=30
short_settle_seconds=14
rig_limit_seconds_main=60

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
fake_logind_binary=$script_dir/../zig-out/bin/fake-logind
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

# Starts a private PipeWire with one null sink, then WirePlumber.
start_sound_server() {
	sound_config=$CHECK_DIR/sound-config
	mkdir -p "$sound_config/pipewire/pipewire.conf.d" "$CHECK_DIR/sound-state"
	cat >"$sound_config/pipewire/pipewire.conf.d/null-sink.conf" <<'EOF'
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
EOF
	XDG_CONFIG_HOME=$sound_config pipewire >"$CHECK_DIR/pipewire.log" 2>&1 &
	record_daemon $!
	sleep "$sound_start_seconds"
	XDG_CONFIG_HOME=$sound_config XDG_STATE_HOME=$CHECK_DIR/sound-state \
		wireplumber >"$CHECK_DIR/wireplumber.log" 2>&1 &
	record_daemon $!
	sleep "$sound_start_seconds"
}

# Runs inside the rig: the private bus as the system bus, fake logind, the
# fake backlight folder, PipeWire, and the case's actions next to the daemon.
osd_session() {
	begin_session
	start_private_bus "$CHECK_DIR/bus-address"
	DBUS_SYSTEM_BUS_ADDRESS=$private_bus_address
	# An empty folder of its own, so no other PipeWire is ever found.
	PIPEWIRE_RUNTIME_DIR=$CHECK_DIR/pipewire-run
	mkdir -p "$PIPEWIRE_RUNTIME_DIR" "$CHECK_DIR/backlight/$backlight_name"
	chmod 700 "$PIPEWIRE_RUNTIME_DIR"
	export DBUS_SYSTEM_BUS_ADDRESS PIPEWIRE_RUNTIME_DIR
	echo "$backlight_max" >"$CHECK_DIR/backlight/$backlight_name/max_brightness"
	echo "$backlight_start" >"$CHECK_DIR/backlight/$backlight_name/brightness"
	"$fake_logind_binary" "$CHECK_DIR/backlight" >"$CHECK_DIR/logind.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	sleep "$fake_start_seconds"
	start_sound_server
	"$CHECK_ACTIONS" &
	session_helper_pid=$!
	daemon_session
}

# The main case: every kind of change, one after another, with a screenshot each.
main_actions() {
	# Inside the grace period: remembered, not shown.
	sleep "$grace_write_delay"
	echo 100 >"$CHECK_DIR/backlight/$backlight_name/brightness"
	sleep "$start_wait_seconds"
	shoot grace
	shell_command brightness set 40 >"$CHECK_DIR/brightness-reply.txt"
	sleep "$step_seconds"
	shoot brightness
	sleep "$hide_wait_seconds"
	shoot hidden
	echo "$outside_raw" >"$CHECK_DIR/backlight/$backlight_name/brightness"
	sleep "$step_seconds"
	shoot outside
	sleep "$hide_wait_seconds"
	timeout "$wpctl_limit_seconds" wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.3
	sleep "$step_seconds"
	shoot volume
	sleep "$hide_wait_seconds"
	shell_command volume mute >"$CHECK_DIR/mute-reply.txt"
	sleep "$step_seconds"
	shoot muted
}

# One brightness change and a screenshot; for the short cases.
single_actions() {
	sleep "$start_wait_seconds"
	shell_command brightness set 40 >"$CHECK_DIR/brightness-reply.txt"
	shell_command volume set 55 >"$CHECK_DIR/volume-reply.txt"
	sleep "$step_seconds"
	shoot single
	sleep "$hide_wait_seconds"
	shoot hidden
}

# Shows the panel, then a reload turns the OSD off while it is still up.
reload_actions() {
	sleep "$start_wait_seconds"
	shell_command brightness set 40 >"$CHECK_DIR/brightness-reply.txt"
	sleep "$step_seconds"
	shoot shown
	config_for false false >"$CHECK_CONF"
	# A plain "ok" prints nothing, so record the exit status instead.
	if "$shell_binary" reload 2>/dev/null; then
		echo reloaded >"$CHECK_DIR/reload-reply.txt"
	fi
	sleep "$step_seconds"
	shoot reloaded
}

# Usage: run_osd_case name config actions settle_seconds
run_osd_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	CHECK_ACTIONS=$3
	settle_seconds=$4
	export CHECK_DIR CHECK_ACTIONS
	run_case "$1" "$2" ''
}

# Usage: config_for animation_enabled osd_enabled [timeout_ms]
config_for() {
	printf '[theme]\nicon_font = Material Icons\n[osd]\nenabled = %s\ntimeout_ms = %s\nbacklight_dir = %s/backlight\n[animation]\nenabled = %s\n' \
		"$2" "${3:-$osd_timeout_ms}" "$CHECK_DIR" "$1"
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

# Usage: config_of_case name animation_enabled osd_enabled [timeout_ms]
# Sets CHECK_DIR early so the config can name the fake backlight folder.
config_of_case() {
	CHECK_DIR=$work_dir/$1-extra
	config_for "$2" "$3" "${4:-}"
}

case_main() {
	rig_limit_seconds=$rig_limit_seconds_main
	config=$(config_of_case main false true)
	run_osd_case main "$config" main_actions "$main_settle_seconds"
	expect_other_pixel_in "$CHECK_DIR/grace.ppm" "a change inside the startup grace shows nothing" "$probe_x" "$probe_y" "$card_rgb"
	expect_log_lines "nothing was shown before the first command" 'osd: show brightness 39$' 0
	expect_file_has "$CHECK_DIR/brightness-reply.txt" "brightness set answers the value" '^ok 40$'
	expect_log_lines "brightness set is shown" 'osd: show brightness 40$' 1
	expect_pixel_in "$CHECK_DIR/brightness.ppm" "the panel shows at the bottom centre" "$probe_x" "$probe_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/hidden.ppm" "the panel hides after timeout_ms" "$probe_x" "$probe_y" "$card_rgb"
	expect_file_has "$CHECK_DIR/backlight/$backlight_name/brightness" "logind wrote the raw value, then the outside write followed" "^$outside_raw\$"
	expect_log_lines "an outside brightness write is shown" 'osd: show brightness 78$' 1
	expect_pixel_in "$CHECK_DIR/outside.ppm" "the panel shows for an outside change" "$probe_x" "$probe_y" "$card_rgb"
	expect_log_lines "a wpctl volume change is shown" 'osd: show volume 30$' 1
	expect_pixel_in "$CHECK_DIR/volume.ppm" "the panel shows for the volume" "$probe_x" "$probe_y" "$card_rgb"
	expect_file_has "$CHECK_DIR/mute-reply.txt" "volume mute answers" '^ok 30 muted$'
	expect_log_lines "muting is shown" 'osd: show volume 30 muted$' 1
	expect_pixel_in "$CHECK_DIR/muted.ppm" "the panel shows for the mute" "$probe_x" "$probe_y" "$card_rgb"
	expect_log_lines "every panel hides again" 'osd: hidden$' 4
	expect_log_lines "without animation no frames are asked" 'anim: start osd in$' 0
}

case_animation() {
	config=$(config_of_case animation true true)
	run_osd_case animation "$config" single_actions "$short_settle_seconds"
	expect_log_lines "with animation on the panel fades in" 'anim: start osd in$' 1
	expect_pixel_in "$CHECK_DIR/single.ppm" "the animated panel settles in place" "$probe_x" "$probe_y" "$card_rgb"
	expect_other_pixel_in "$CHECK_DIR/hidden.ppm" "the animated panel hides" "$probe_x" "$probe_y" "$card_rgb"
}

# The panel's own countdown is long here, so only the reload can hide it.
case_reload() {
	config=$(config_of_case reload false true "$reload_timeout_ms")
	run_osd_case reload "$config" reload_actions "$short_settle_seconds"
	expect_pixel_in "$CHECK_DIR/shown.ppm" "the panel is up before the reload" "$probe_x" "$probe_y" "$card_rgb"
	expect_file_has "$CHECK_DIR/reload-reply.txt" "the reload is accepted" '^reloaded$'
	expect_log_lines "turning the OSD off hides the panel" 'osd: hidden$' 1
	expect_other_pixel_in "$CHECK_DIR/reloaded.ppm" "the panel is gone right after the reload" "$probe_x" "$probe_y" "$card_rgb"
}

case_disabled() {
	config=$(config_of_case disabled false false)
	run_osd_case disabled "$config" single_actions "$short_settle_seconds"
	expect_file_has "$CHECK_DIR/brightness-reply.txt" "the verb still answers when off" '^ok 40$'
	expect_file_has "$CHECK_DIR/backlight/$backlight_name/brightness" "the verb still sets the backlight" "^$raw_for_40\$"
	expect_file_has "$CHECK_DIR/volume-reply.txt" "volume set still answers when off" '^ok 55$'
	expect_log_lines "enabled = false shows nothing" 'osd: ' 0
	expect_other_pixel_in "$CHECK_DIR/single.ppm" "enabled = false draws no panel" "$probe_x" "$probe_y" "$card_rgb"
}

if [ "${1:-}" = --session ]; then
	osd_session
	exit 0
fi

begin_check osd
[ -x "$fake_logind_binary" ] || {
	echo "FAIL: build $fake_logind_binary first (zig build fake-logind)"
	exit 1
}
for needed in dbus-daemon pipewire wireplumber wpctl; do
	command -v "$needed" >/dev/null 2>&1 || {
		echo "SKIP: $needed is not installed"
		exit 0
	}
done

case_main
case_animation
case_reload
case_disabled

[ "$failures" -eq 0 ]
