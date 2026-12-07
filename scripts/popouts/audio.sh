#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Audio popout check: private PipeWire, two null sinks, wpctl.
# Sourced by check-popouts.sh, which gives it the shared helpers.
# shellcheck disable=SC2154,SC2034 # shared names come from check-popouts.sh, and it uses ours

audio_config='[theme]
icon_font = Material Icons
[bar]
right = audio, clock'
# Longest a wpctl call may take.
wpctl_limit_seconds=5
sound_start_seconds=1
# The audio card is 280 wide and clamped to the right edge, so it spans
# x 994-1273 from y 42. On it: the volume slider at its middle (50 %), the
# mute row's switch, and the second row of the output list.
card_x_audio=1000
slider_x=1110
slider_y=102
mute_x=1230
mute_y=129
mute_pixel_x=1240
second_sink_x=1100
second_sink_y=229
# Starts a private PipeWire with two null sinks, then WirePlumber. The first
# sink has the higher priority, so it is the default until the check switches.
# Both read their config and state from $CHECK_DIR only.
start_sound_server() {
	sound_config=$CHECK_DIR/sound-config
	mkdir -p "$sound_config/pipewire/pipewire.conf.d" "$CHECK_DIR/sound-state"
	cat >"$sound_config/pipewire/pipewire.conf.d/null-sinks.conf" <<'EOF'
context.objects = [
    { factory = adapter
        args = {
            factory.name     = support.null-audio-sink
            node.name        = "ryoku-test-sink"
            node.description = "Ryoku test sink"
            media.class      = Audio/Sink
            audio.position   = [ FL FR ]
            priority.session = 2000
            object.linger    = true
        }
    }
    { factory = adapter
        args = {
            factory.name     = support.null-audio-sink
            node.name        = "ryoku-second-sink"
            node.description = "Ryoku second sink"
            media.class      = Audio/Sink
            audio.position   = [ FL FR ]
            priority.session = 1000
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

# Opens the card, then sets the volume with a click and a scroll, mutes, and
# makes the second output the default. wpctl's answers go to files.
audio_pointer_actions() {
	sleep "$start_wait_seconds"
	point move "$battery_x" "$battery_y"
	sleep "$step_seconds"
	shoot hover
	point move "$slider_x" "$slider_y"
	point click
	sleep "$step_seconds"
	timeout "$wpctl_limit_seconds" wpctl get-volume @DEFAULT_AUDIO_SINK@ >"$CHECK_DIR/volume-clicked.txt" 2>&1
	point scroll 1
	sleep "$step_seconds"
	timeout "$wpctl_limit_seconds" wpctl get-volume @DEFAULT_AUDIO_SINK@ >"$CHECK_DIR/volume-scrolled.txt" 2>&1
	shoot unmuted
	point move "$mute_x" "$mute_y"
	point click
	sleep "$step_seconds"
	timeout "$wpctl_limit_seconds" wpctl get-volume @DEFAULT_AUDIO_SINK@ >"$CHECK_DIR/volume-muted.txt" 2>&1
	shoot muted
	point move "$second_sink_x" "$second_sink_y"
	point click
	sleep "$step_seconds"
	timeout "$wpctl_limit_seconds" wpctl inspect @DEFAULT_AUDIO_SINK@ >"$CHECK_DIR/default-sink.txt" 2>&1
	shoot switched
}

case_audio() {
	settle_seconds=$long_settle_seconds
	run_popout_case audio "$audio_config" audio_pointer_actions no yes
	expect_pixel_in "$CHECK_DIR/hover.ppm" "hovering the audio module opens its card" "$card_x_audio" "$card_y" "$card_rgb"
	expect_log_lines "a slider click sets the volume" 'audio: set volume 50%$' 1
	expect_file_has "$CHECK_DIR/volume-clicked.txt" "PipeWire has the clicked volume" 'Volume: 0.50'
	expect_log_lines "a scroll steps the volume down" 'audio: set volume 45%$' 1
	expect_file_has "$CHECK_DIR/volume-scrolled.txt" "PipeWire has the scrolled volume" 'Volume: 0.45'
	expect_log_lines "the mute row mutes" 'audio: set mute on$' 1
	expect_file_has "$CHECK_DIR/volume-muted.txt" "PipeWire is muted" 'MUTED'
	unmuted=$(read_pixel "$CHECK_DIR/unmuted.ppm" "$mute_pixel_x" "$mute_y")
	expect_other_pixel_in "$CHECK_DIR/muted.ppm" "the mute switch changes" "$mute_pixel_x" "$mute_y" "$unmuted"
	expect_log_lines "a click on the other output chooses it" 'audio: set default Ryoku second sink$' 1
	expect_file_has "$CHECK_DIR/default-sink.txt" "the second output is the default" 'ryoku-second-sink'
}
