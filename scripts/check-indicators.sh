#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Headless check of the bar's indicators that read system services. A private
# bus stands in for the system bus (DBUS_SYSTEM_BUS_ADDRESS) with a fake
# service on it. Battery: no system bus by default, the charge shown and then
# changed live, and a missing UPower giving one log line with the bar intact.
# Network: wifi, then a changed strength, a wired link and no connection, and
# a missing NetworkManager giving one log line with the bar intact.
# Bluetooth: the adapter on, devices added and connected, one removed, then
# the adapter off, and a missing BlueZ giving one log line with the bar intact.
# Audio: a private PipeWire with a null sink and WirePlumber; the volume shown,
# then changed and muted with wpctl, and a missing PipeWire giving one log
# line with the off icon.
set -eu

# Theme colours as "r g b" (src/theme.zig defaults, no config overrides).
battery_config='[theme]
icon_font = Material Icons
[bar]
right = battery, clock'
# Pixels inside the right pill (rows 5..31, ends at x 1274) for the cases.
pill_x=1260
pill_y=8
# The middle of the battery icon: solid for a full battery (battery_full) and
# the empty inside of the outline once it charges (battery_charging_full).
# The two icons exist in the test font "Material Icons" as well as in the
# default "Material Symbols Rounded".
icon_x=1169
icon_y=18
icon_rgb='245 243 255'
pill_rgb='38 36 45'
network_config='[theme]
icon_font = Material Icons
[bar]
right = network, clock'
# A point inside the network icon: lit for strong wifi (wifi) and the
# dimmed off icon (signal_wifi_off) once there is no connection.
network_icon_x=1204
network_icon_y=14
network_wifi_rgb='245 243 255'
network_off_rgb='154 163 200'
bluetooth_config='[theme]
icon_font = Material Icons
[bar]
right = bluetooth, clock'
# A point inside the bluetooth icon: lit while the adapter is on
# (bluetooth, then bluetooth_connected) and dimmed once it is off
# (bluetooth_disabled).
bluetooth_icon_x=1208
bluetooth_icon_y=18
bluetooth_on_rgb='245 243 255'
bluetooth_off_rgb='154 163 200'
audio_config='[theme]
icon_font = Material Icons
[bar]
right = audio, clock'
# Points inside the speaker icon, which moves as the percent text beside it
# changes width: lit at 100% (volume_up) and at 30% (volume_down), dimmed
# once muted (volume_off beside "30%") and without PipeWire (no text).
audio_full_x=1163
audio_lowered_x=1173
audio_no_text_x=1205
audio_icon_y=17
audio_on_rgb='245 243 255'
audio_off_rgb='154 163 200'
# Seconds the session waits for each step.
start_wait_seconds=3
change_wait_seconds=2
network_step_seconds=1
fake_start_seconds=1
sound_start_seconds=1
# Longest a wpctl call may take.
wpctl_limit_seconds=5
# Rig settle time for the long cases: the waits above plus slack.
long_settle_seconds=14
default_settle_seconds=3

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
work_dir=
fake_upower_binary=$script_dir/../zig-out/bin/fake-upower
fake_network_binary=$script_dir/../zig-out/bin/fake-network-manager
fake_bluez_binary=$script_dir/../zig-out/bin/fake-bluez
# shellcheck source=scripts/check-common.sh
. "$script_dir/check-common.sh"

# Usage: start_fake name binary args...
# Starts a fake service reading live changes from the fifo $CHECK_DIR/name.in.
start_fake() {
	fake_name=$1
	fake_binary=$2
	shift 2
	mkfifo "$CHECK_DIR/$fake_name.in"
	# Read-write open, so starting does not wait for a writer.
	"$fake_binary" "$@" <>"$CHECK_DIR/$fake_name.in" >"$CHECK_DIR/$fake_name.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	# The shell reads the service once at start, so it must be up by then.
	sleep "$fake_start_seconds"
}

# Runs inside the rig. Starts the private bus and, as the case asks, the fake
# services; takes screenshots before and after the services change.
indicator_session() {
	begin_session
	start_private_bus "$CHECK_DIR/bus-address"
	DBUS_SYSTEM_BUS_ADDRESS=$private_bus_address
	# An empty folder of its own, so no other PipeWire is ever found.
	PIPEWIRE_RUNTIME_DIR=$CHECK_DIR/pipewire-run
	mkdir -p "$PIPEWIRE_RUNTIME_DIR"
	chmod 700 "$PIPEWIRE_RUNTIME_DIR"
	export DBUS_SYSTEM_BUS_ADDRESS PIPEWIRE_RUNTIME_DIR
	if [ "${CHECK_BATTERY:-}" = yes ]; then
		start_fake upower "$fake_upower_binary" 100 discharging
		battery_actions &
		session_helper_pid=$!
	fi
	if [ "${CHECK_NETWORK:-}" = yes ]; then
		start_fake network "$fake_network_binary" wifi 90
		network_actions &
		session_helper_pid=$!
	fi
	if [ "${CHECK_BLUETOOTH:-}" = yes ]; then
		start_fake bluez "$fake_bluez_binary" on
		bluetooth_actions &
		session_helper_pid=$!
	fi
	if [ "${CHECK_AUDIO:-}" = yes ]; then
		start_sound_server
		audio_actions &
		session_helper_pid=$!
	fi
	daemon_session
}

# Starts a private PipeWire with one null sink, then WirePlumber to make it
# the default sink. Both read their config and state from $CHECK_DIR only.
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

# Background part of the audio session: the volume lowered, then muted, one
# step apart so each is seen and logged.
audio_actions() {
	sleep "$start_wait_seconds"
	grim -t ppm "$CHECK_DIR/before.ppm"
	timeout "$wpctl_limit_seconds" wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.3
	sleep "$network_step_seconds"
	grim -t ppm "$CHECK_DIR/middle.ppm"
	timeout "$wpctl_limit_seconds" wpctl set-mute @DEFAULT_AUDIO_SINK@ 1
	sleep "$network_step_seconds"
	grim -t ppm "$CHECK_DIR/after.ppm"
}

# Background part of the battery session: screenshots around a change.
battery_actions() {
	sleep "$start_wait_seconds"
	grim -t ppm "$CHECK_DIR/before.ppm"
	echo '55 charging' >"$CHECK_DIR/upower.in"
	sleep "$change_wait_seconds"
	grim -t ppm "$CHECK_DIR/after.ppm"
}

# Background part of the network session: a changed strength, a wired link,
# then no connection, one step apart so each is seen and logged.
network_actions() {
	sleep "$start_wait_seconds"
	grim -t ppm "$CHECK_DIR/before.ppm"
	for change in 'wifi 40' ethernet offline; do
		echo "$change" >"$CHECK_DIR/network.in"
		sleep "$network_step_seconds"
	done
	grim -t ppm "$CHECK_DIR/after.ppm"
}

# Background part of the bluetooth session: devices come, connect and go one
# step apart so each is seen and logged, then the adapter goes off.
bluetooth_actions() {
	sleep "$start_wait_seconds"
	grim -t ppm "$CHECK_DIR/before.ppm"
	for change in 'add 1' 'connect 1' 'add 2' 'connect 2'; do
		echo "$change" >"$CHECK_DIR/bluez.in"
		sleep "$network_step_seconds"
	done
	grim -t ppm "$CHECK_DIR/middle.ppm"
	for change in 'remove 1' 'power off'; do
		echo "$change" >"$CHECK_DIR/bluez.in"
		sleep "$network_step_seconds"
	done
	grim -t ppm "$CHECK_DIR/after.ppm"
}

# Usage: run_indicator_case name config battery network bluetooth audio
run_indicator_case() {
	CHECK_DIR=$work_dir/$1-extra
	mkdir -p "$CHECK_DIR"
	CHECK_BATTERY=$3
	CHECK_NETWORK=$4
	CHECK_BLUETOOTH=$5
	CHECK_AUDIO=$6
	export CHECK_DIR CHECK_BATTERY CHECK_NETWORK CHECK_BLUETOOTH CHECK_AUDIO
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

case_default() {
	settle_seconds=$default_settle_seconds
	run_indicator_case default '' no no no no
	expect_log_lines "the default config logs no indicator or system bus lines" '\(battery:\|network:\|bluetooth:\|audio:\|system_bus\)' 0
}

case_battery() {
	settle_seconds=$long_settle_seconds
	run_indicator_case battery "$battery_config" yes no no no
	expect_log_lines "the first reading is logged" 'battery: 100% discharging' 1
	expect_log_lines "the changed reading is logged" 'battery: 55% charging' 1
	expect_pixel_in "$CHECK_DIR/before.ppm" "the full battery icon is drawn" "$icon_x" "$icon_y" "$icon_rgb"
	expect_pixel_in "$CHECK_DIR/after.ppm" "the charging icon replaces it" "$icon_x" "$icon_y" "$pill_rgb"
}

case_no_upower() {
	settle_seconds=$default_settle_seconds
	run_indicator_case noupower "$battery_config" no no no no
	expect_log_lines "a missing UPower gives one log line" 'battery: no UPower' 1
	expect_pixel_in "$shot" "the bar is still drawn" "$pill_x" "$pill_y" "$pill_rgb"
}

case_network() {
	settle_seconds=$long_settle_seconds
	run_indicator_case network "$network_config" no yes no no
	expect_log_lines "the first reading is logged" 'network: wifi 90%' 1
	expect_log_lines "a changed strength is logged" 'network: wifi 40%' 1
	expect_log_lines "a wired link is logged" 'network: ethernet' 1
	expect_log_lines "no connection is logged" 'network: offline' 1
	expect_pixel_in "$CHECK_DIR/before.ppm" "the wifi icon is drawn" "$network_icon_x" "$network_icon_y" "$network_wifi_rgb"
	expect_pixel_in "$CHECK_DIR/after.ppm" "the off icon replaces it, dimmed" "$network_icon_x" "$network_icon_y" "$network_off_rgb"
}

case_no_network_manager() {
	settle_seconds=$default_settle_seconds
	run_indicator_case nonm "$network_config" no no no no
	expect_log_lines "a missing NetworkManager gives one log line" 'network: no NetworkManager' 1
	expect_pixel_in "$shot" "the bar is still drawn" "$pill_x" "$pill_y" "$pill_rgb"
}

case_bluetooth() {
	settle_seconds=$long_settle_seconds
	run_indicator_case bluetooth "$bluetooth_config" no no yes no
	expect_log_lines "the adapter being on is logged" 'bluetooth: on$' 1
	expect_log_lines "a connected device is logged" 'bluetooth: 1 connected' 2
	expect_log_lines "a second connected device is logged" 'bluetooth: 2 connected' 1
	expect_log_lines "the adapter going off is logged" 'bluetooth: off$' 1
	expect_pixel_in "$CHECK_DIR/before.ppm" "the on icon is drawn" "$bluetooth_icon_x" "$bluetooth_icon_y" "$bluetooth_on_rgb"
	expect_pixel_in "$CHECK_DIR/middle.ppm" "the connected icon is drawn" "$bluetooth_icon_x" "$bluetooth_icon_y" "$bluetooth_on_rgb"
	expect_pixel_in "$CHECK_DIR/after.ppm" "the disabled icon is dimmed" "$bluetooth_icon_x" "$bluetooth_icon_y" "$bluetooth_off_rgb"
}

case_no_bluez() {
	settle_seconds=$default_settle_seconds
	run_indicator_case nobluez "$bluetooth_config" no no no no
	expect_log_lines "a missing BlueZ gives one log line" 'bluetooth: no BlueZ' 1
	expect_pixel_in "$shot" "the bar is still drawn" "$pill_x" "$pill_y" "$pill_rgb"
}

case_audio() {
	settle_seconds=$long_settle_seconds
	run_indicator_case audio "$audio_config" no no no yes
	expect_log_lines "the first volume is logged" 'audio: 100%$' 1
	expect_log_lines "a lowered volume is logged" 'audio: 30%$' 1
	expect_log_lines "muting is logged" 'audio: 30% muted$' 1
	expect_pixel_in "$CHECK_DIR/before.ppm" "the speaker icon is drawn" "$audio_full_x" "$audio_icon_y" "$audio_on_rgb"
	expect_pixel_in "$CHECK_DIR/middle.ppm" "a quieter speaker is still lit" "$audio_lowered_x" "$audio_icon_y" "$audio_on_rgb"
	expect_pixel_in "$CHECK_DIR/after.ppm" "the muted icon is dimmed" "$audio_lowered_x" "$audio_icon_y" "$audio_off_rgb"
	expect_log_lines "the system bus stays closed for audio alone" 'system_bus' 0
}

case_no_pipewire() {
	settle_seconds=$default_settle_seconds
	run_indicator_case nopipewire "$audio_config" no no no no
	expect_log_lines "a missing PipeWire gives one log line" 'audio: no pipewire' 1
	expect_pixel_in "$shot" "the bar is still drawn" "$pill_x" "$pill_y" "$pill_rgb"
	expect_pixel_in "$shot" "the off icon is drawn, dimmed" "$audio_no_text_x" "$audio_icon_y" "$audio_off_rgb"
}

if [ "${1:-}" = --session ]; then
	indicator_session
	exit 0
fi

begin_check indicators
[ -x "$fake_upower_binary" ] || {
	echo "FAIL: build $fake_upower_binary first (zig build fake-upower)"
	exit 1
}
[ -x "$fake_network_binary" ] || {
	echo "FAIL: build $fake_network_binary first (zig build fake-network-manager)"
	exit 1
}
[ -x "$fake_bluez_binary" ] || {
	echo "FAIL: build $fake_bluez_binary first (zig build fake-bluez)"
	exit 1
}
command -v dbus-daemon >/dev/null 2>&1 || {
	echo "SKIP: dbus-daemon is not installed"
	exit 0
}

case_default
case_battery
case_no_upower
case_network
case_no_network_manager
case_bluetooth
case_no_bluez
if command -v pipewire >/dev/null 2>&1 && command -v wireplumber >/dev/null 2>&1; then
	case_audio
else
	echo "SKIP: pipewire or wireplumber is not installed"
fi
case_no_pipewire

[ "$failures" -eq 0 ]
