// SPDX-License-Identifier: GPL-3.0-or-later
// Private to the PipeWire shim: the connection state shared by
// pipewire_shim.c (following sinks) and pipewire_controls.c (changing them).
// Zig never sees this; it only sees c.h.

#ifndef RYOKU_PIPEWIRE_SHIM_H
#define RYOKU_PIPEWIRE_SHIM_H

#include <errno.h>
#include <stdlib.h>
#include <string.h>

#include <pipewire/extensions/metadata.h>
#include <pipewire/pipewire.h>
#include <spa/param/props.h>
#include <spa/pod/builder.h>
#include <spa/pod/iter.h>
#include <spa/utils/json.h>

#include "c.h"

// The most sinks remembered; more are ignored (and cannot be the default).
#define MAX_SINKS 64
// Longest node name kept, with its terminating zero.
#define NAME_CAPACITY 256
// The most channel volumes read from one Props.
#define MAX_CHANNELS 64
// Channels assumed until the sink's Props say how many there are.
#define DEFAULT_CHANNELS 2
// Room for a Props object with MAX_CHANNELS volumes, and for the JSON of a
// default sink request.
#define POD_CAPACITY 1024
#define JSON_CAPACITY (NAME_CAPACITY + 16)

struct sink_entry {
	uint32_t id;
	char name[NAME_CAPACITY];
	char description[RYOKU_AUDIO_DESCRIPTION_CAPACITY];
};

struct ryoku_audio {
	struct pw_loop *loop;
	struct pw_context *context;
	struct pw_core *core;
	struct spa_hook core_listener;
	struct pw_registry *registry;
	struct spa_hook registry_listener;

	// The "default" metadata, which names the default sink.
	struct pw_metadata *metadata;
	uint32_t metadata_id;
	struct spa_hook metadata_listener;
	char default_name[NAME_CAPACITY];

	// The default sink's node while it is bound.
	struct pw_node *node;
	uint32_t node_id;
	struct spa_hook node_listener;

	struct sink_entry sinks[MAX_SINKS];
	size_t sink_count;

	// How many channels the default sink's volume has.
	uint32_t channels;

	struct ryoku_audio_reading reading;
	bool changed;
	// A negative errno once the connection broke, else 0.
	int error;
};

#endif
