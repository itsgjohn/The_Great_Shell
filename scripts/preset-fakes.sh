# shellcheck shell=sh
# shellcheck disable=SC2154 # script_dir and private_bus_address come from the loader
# SPDX-License-Identifier: GPL-3.0-or-later
# Starts the private bus and every fake the ryoku preset needs (UPower,
# NetworkManager, BlueZ, an MPRIS player, a polkit authority, a private
# PipeWire, the fake Mango). Shared by check-presets.sh and
# measure-lightness.sh. Loaded with `.` after check-common.sh, so script_dir,
# CHECK_DIR, record_daemon, start_private_bus and session_extra_pids exist.

fake_start_seconds=1
sound_start_seconds=1
socket_wait_tries=10

monitors_json='{"monitors":[{"name":"HEADLESS-1","active":true,"layout_symbol":"T","active_client":{"id":1,"title":"Hello from Mango","appid":"foot"}}]}'
tags_json='{"all_tags":[{"monitor":"HEADLESS-1","tags":[{"index":1,"is_active":true,"is_urgent":false,"client_count":1},{"index":2,"is_active":false,"is_urgent":false,"client_count":0}],"active_tags":[1]}]}'

fake_mango_binary=$script_dir/../zig-out/bin/fake-mango
fake_upower_binary=$script_dir/../zig-out/bin/fake-upower
fake_network_binary=$script_dir/../zig-out/bin/fake-network-manager
fake_bluez_binary=$script_dir/../zig-out/bin/fake-bluez
fake_mpris_binary=$script_dir/../zig-out/bin/fake-mpris-player
fake_polkit_binary=$script_dir/../zig-out/bin/fake-polkit

# Usage: start_fake name binary args...  (reads commands from a fifo)
start_fake() {
	fake_name=$1
	fake_binary=$2
	shift 2
	mkfifo "$CHECK_DIR/$fake_name.in"
	"$fake_binary" "$@" <>"$CHECK_DIR/$fake_name.in" >"$CHECK_DIR/$fake_name.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
}

wait_for_socket() {
	tries=0
	while [ ! -S "$1" ] && [ "$tries" -lt "$socket_wait_tries" ]; do
		sleep 1
		tries=$((tries + 1))
	done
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
	XDG_CONFIG_HOME=$sound_config pipewire >"$CHECK_DIR/pipewire.log" 2>&1 &
	record_daemon $!
	sleep "$sound_start_seconds"
	XDG_CONFIG_HOME=$sound_config XDG_STATE_HOME=$CHECK_DIR/sound-state \
		wireplumber >"$CHECK_DIR/wireplumber.log" 2>&1 &
	record_daemon $!
	sleep "$sound_start_seconds"
}

# Starts the private bus and every fake the ryoku preset needs.
start_fakes() {
	start_private_bus "$CHECK_DIR/bus-address"
	DBUS_SYSTEM_BUS_ADDRESS=$private_bus_address
	DBUS_SESSION_BUS_ADDRESS=$private_bus_address
	XDG_SESSION_ID=1
	PIPEWIRE_RUNTIME_DIR=$CHECK_DIR/pipewire-run
	mkdir -p "$PIPEWIRE_RUNTIME_DIR"
	chmod 700 "$PIPEWIRE_RUNTIME_DIR"
	export DBUS_SYSTEM_BUS_ADDRESS DBUS_SESSION_BUS_ADDRESS XDG_SESSION_ID PIPEWIRE_RUNTIME_DIR
	start_fake upower "$fake_upower_binary" 100 discharging
	start_fake network "$fake_network_binary" wifi 90
	start_fake bluez "$fake_bluez_binary" on
	start_fake music "$fake_mpris_binary"
	# --refuse: the agent registers, the authority says no, no card is shown.
	"$fake_polkit_binary" --refuse >"$CHECK_DIR/polkit.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	start_sound_server
	unset MANGO_INSTANCE_SIGNATURE
	mkdir -p "$CHECK_DIR/mango"
	printf '%s\n' "$monitors_json" >"$CHECK_DIR/mango/monitors.json"
	printf '%s\n' "$tags_json" >"$CHECK_DIR/mango/tags.json"
	"$fake_mango_binary" "$CHECK_DIR/mango/mango.sock" "$CHECK_DIR/mango/monitors.json" \
		"$CHECK_DIR/mango/tags.json" >"$CHECK_DIR/mango/requests.log" 2>&1 &
	session_extra_pids="$session_extra_pids $!"
	wait_for_socket "$CHECK_DIR/mango/mango.sock"
	MANGO_INSTANCE_SIGNATURE=$CHECK_DIR/mango/mango.sock
	export MANGO_INSTANCE_SIGNATURE
	sleep "$fake_start_seconds"
}
