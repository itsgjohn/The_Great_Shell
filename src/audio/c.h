// SPDX-License-Identifier: GPL-3.0-or-later
// The small C shim over libpipewire (pipewire_shim.c), translated to Zig as
// `audio_c`. PipeWire's API is mostly inline functions and macros, so the
// shim does the PipeWire calls and hands Zig plain values. Only
// src/audio/pipewire_client.zig imports it.

#ifndef RYOKU_AUDIO_C_H
#define RYOKU_AUDIO_C_H

#include <stdbool.h>
#include <stdint.h>

/// How many output devices a reading lists, and the longest description
/// kept for each (with its terminating zero).
#define RYOKU_AUDIO_LISTED_SINKS 4
#define RYOKU_AUDIO_DESCRIPTION_CAPACITY 48

/// One connection to PipeWire that follows the default sink.
struct ryoku_audio;

/// One output device, as the popout lists it.
struct ryoku_audio_sink {
	/// The device's human-readable name, cut at a character boundary.
	unsigned char description[RYOKU_AUDIO_DESCRIPTION_CAPACITY];
	bool is_default;
};

/// What the default sink looks like right now.
struct ryoku_audio_reading {
	/// False until a default sink is known and its volume has been read.
	bool has_sink;
	/// The average linear channel volume (1.0 is 100 % before the cubic scale).
	float volume;
	bool muted;
	/// The output devices in the order PipeWire announced them.
	uint32_t sink_count;
	struct ryoku_audio_sink sinks[RYOKU_AUDIO_LISTED_SINKS];
};

/// Connects to the PipeWire server. Returns NULL and puts a negative errno
/// in *error_out when there is none.
struct ryoku_audio *ryoku_audio_open(int *error_out);

/// The fd that becomes readable when PipeWire has work for `ryoku_audio_dispatch`.
int ryoku_audio_fd(const struct ryoku_audio *audio);

/// Runs PipeWire's work without waiting. Returns 0, or a negative errno once
/// the connection is broken.
int ryoku_audio_dispatch(struct ryoku_audio *audio);

/// Copies the reading into *out. Returns true when it changed since the
/// last call.
bool ryoku_audio_take_changed(struct ryoku_audio *audio, struct ryoku_audio_reading *out);

/// Sets every channel of the default sink to `volume` (linear, 1.0 is 100 %
/// before the cubic scale). Does nothing without a default sink.
void ryoku_audio_set_volume(struct ryoku_audio *audio, float volume);

/// Mutes or unmutes the default sink.
void ryoku_audio_set_mute(struct ryoku_audio *audio, bool muted);

/// Makes the listed sink number `index` the default one, through the
/// "default" metadata. Returns false when there is no such sink or no metadata.
bool ryoku_audio_set_default(struct ryoku_audio *audio, uint32_t index);

/// Disconnects and frees `audio`.
void ryoku_audio_close(struct ryoku_audio *audio);

#endif
