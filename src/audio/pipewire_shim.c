// SPDX-License-Identifier: GPL-3.0-or-later
// The C side of the audio indicator: connects to PipeWire, finds the default
// sink through the "default" metadata (`default.audio.sink`) and follows its
// volume and mute through the node's Props. PipeWire's API is inline
// functions and macros that Zig cannot call, so this shim does the PipeWire
// work and pipewire_client.zig only sees the functions in c.h.


#include "pipewire_shim.h"

static const char default_metadata_name[] = "default";
static const char default_sink_key[] = "default.audio.sink";
static const char sink_media_class[] = "Audio/Sink";

// Props carry the volume per channel; the reading keeps their average.
static void on_node_param(void *data, int seq, uint32_t id, uint32_t index,
		uint32_t next, const struct spa_pod *param)
{
	struct ryoku_audio *audio = data;
	(void)seq;
	(void)index;
	(void)next;
	if (id != SPA_PARAM_Props || param == NULL || !spa_pod_is_object(param))
		return;

	const struct spa_pod_object *object = (const struct spa_pod_object *)param;
	const struct spa_pod_prop *prop;
	bool found = false;
	SPA_POD_OBJECT_FOREACH(object, prop) {
		if (prop->key == SPA_PROP_channelVolumes) {
			float volumes[MAX_CHANNELS];
			uint32_t count = spa_pod_copy_array(&prop->value, SPA_TYPE_Float, volumes, MAX_CHANNELS);
			if (count == 0)
				continue;
			float total = 0;
			for (uint32_t channel = 0; channel < count; channel++)
				total += volumes[channel];
			audio->reading.volume = total / count;
			audio->channels = count;
			found = true;
		} else if (prop->key == SPA_PROP_mute) {
			bool muted;
			if (spa_pod_get_bool(&prop->value, &muted) == 0) {
				audio->reading.muted = muted;
				found = true;
			}
		}
	}
	// Other Props objects (such as the node's `params`) say nothing here.
	if (!found)
		return;
	audio->reading.has_sink = true;
	audio->changed = true;
}

static const struct pw_node_events node_events = {
	PW_VERSION_NODE_EVENTS,
	.param = on_node_param,
};

static void unbind_node(struct ryoku_audio *audio)
{
	if (audio->node == NULL)
		return;
	spa_hook_remove(&audio->node_listener);
	pw_proxy_destroy((struct pw_proxy *)audio->node);
	audio->node = NULL;
	audio->node_id = SPA_ID_INVALID;
}

static void bind_node(struct ryoku_audio *audio, uint32_t id)
{
	audio->node = pw_registry_bind(audio->registry, id, PW_TYPE_INTERFACE_Node, PW_VERSION_NODE, 0);
	if (audio->node == NULL)
		return;
	audio->node_id = id;
	spa_zero(audio->node_listener);
	pw_node_add_listener(audio->node, &audio->node_listener, &node_events, audio);
	// Sends the current Props now and again whenever they change.
	uint32_t wanted[] = { SPA_PARAM_Props };
	pw_node_subscribe_params(audio->node, wanted, SPA_N_ELEMENTS(wanted));
}

static uint32_t find_sink(const struct ryoku_audio *audio, const char *name)
{
	if (name[0] == '\0')
		return SPA_ID_INVALID;
	for (size_t index = 0; index < audio->sink_count; index++) {
		if (strcmp(audio->sinks[index].name, name) == 0)
			return audio->sinks[index].id;
	}
	return SPA_ID_INVALID;
}

// Binds the node the metadata names as default, if it is not bound already.
// A new sink keeps the old reading until its own Props arrive, so a switch
// does not flash "no sink".
static void follow_default(struct ryoku_audio *audio)
{
	// node_id is SPA_ID_INVALID whenever no node is bound.
	uint32_t target = find_sink(audio, audio->default_name);
	if (target == audio->node_id)
		return;
	unbind_node(audio);
	if (target != SPA_ID_INVALID) {
		bind_node(audio, target);
		return;
	}
	if (audio->reading.has_sink) {
		spa_zero(audio->reading);
		audio->changed = true;
	}
}

// The value looks like {"name":"alsa_output.pci-0000_00_1f.3.analog-stereo"}.
static int on_metadata_property(void *data, uint32_t subject, const char *key,
		const char *type, const char *value)
{
	struct ryoku_audio *audio = data;
	(void)type;
	if (subject != PW_ID_CORE)
		return 0;
	// A NULL key clears every property.
	if (key != NULL && strcmp(key, default_sink_key) != 0)
		return 0;
	audio->default_name[0] = '\0';
	if (key != NULL && value != NULL) {
		if (spa_json_str_object_find(value, strlen(value), "name", audio->default_name, NAME_CAPACITY) <= 0)
			audio->default_name[0] = '\0';
	}
	// The list marks the default sink, so it changed even if the volume did not.
	audio->changed = true;
	follow_default(audio);
	return 0;
}

static const struct pw_metadata_events metadata_events = {
	PW_VERSION_METADATA_EVENTS,
	.property = on_metadata_property,
};

static void unbind_metadata(struct ryoku_audio *audio)
{
	if (audio->metadata == NULL)
		return;
	spa_hook_remove(&audio->metadata_listener);
	pw_proxy_destroy((struct pw_proxy *)audio->metadata);
	audio->metadata = NULL;
	audio->metadata_id = SPA_ID_INVALID;
}

static void bind_metadata(struct ryoku_audio *audio, uint32_t id)
{
	audio->metadata = pw_registry_bind(audio->registry, id, PW_TYPE_INTERFACE_Metadata, PW_VERSION_METADATA, 0);
	if (audio->metadata == NULL)
		return;
	audio->metadata_id = id;
	spa_zero(audio->metadata_listener);
	pw_metadata_add_listener(audio->metadata, &audio->metadata_listener, &metadata_events, audio);
}

// Copies `source` into `capacity` bytes; a cut never splits a UTF-8 character.
static void copy_text(char *dest, size_t capacity, const char *source)
{
	snprintf(dest, capacity, "%s", source);
	size_t length = strlen(dest);
	if (strlen(source) == length)
		return;
	// `source[length]` is the first dropped byte; a continuation byte means
	// the cut fell inside a character.
	while (length > 0 && (((unsigned char)source[length]) & 0xC0) == 0x80)
		length--;
	dest[length] = '\0';
}

static void add_sink(struct ryoku_audio *audio, uint32_t id, const char *name, const char *description)
{
	if (name == NULL || audio->sink_count == MAX_SINKS)
		return;
	struct sink_entry *entry = &audio->sinks[audio->sink_count];
	entry->id = id;
	snprintf(entry->name, NAME_CAPACITY, "%s", name);
	copy_text(entry->description, sizeof(entry->description), description != NULL ? description : name);
	audio->sink_count++;
	audio->changed = true;
	follow_default(audio);
}

static void remove_sink(struct ryoku_audio *audio, uint32_t id)
{
	for (size_t index = 0; index < audio->sink_count; index++) {
		if (audio->sinks[index].id != id)
			continue;
		// Shift, not swap: the list keeps the order the sinks appeared in.
		memmove(&audio->sinks[index], &audio->sinks[index + 1],
				(audio->sink_count - index - 1) * sizeof(audio->sinks[0]));
		audio->sink_count--;
		audio->changed = true;
		follow_default(audio);
		return;
	}
}

static void on_registry_global(void *data, uint32_t id, uint32_t permissions,
		const char *type, uint32_t version, const struct spa_dict *props)
{
	struct ryoku_audio *audio = data;
	(void)permissions;
	(void)version;
	if (props == NULL)
		return;
	if (spa_streq(type, PW_TYPE_INTERFACE_Metadata)) {
		const char *name = spa_dict_lookup(props, PW_KEY_METADATA_NAME);
		if (audio->metadata == NULL && spa_streq(name, default_metadata_name))
			bind_metadata(audio, id);
		return;
	}
	if (spa_streq(type, PW_TYPE_INTERFACE_Node)) {
		if (spa_streq(spa_dict_lookup(props, PW_KEY_MEDIA_CLASS), sink_media_class))
			add_sink(audio, id, spa_dict_lookup(props, PW_KEY_NODE_NAME),
					spa_dict_lookup(props, PW_KEY_NODE_DESCRIPTION));
	}
}

static void on_registry_global_remove(void *data, uint32_t id)
{
	struct ryoku_audio *audio = data;
	if (id == audio->metadata_id) {
		unbind_metadata(audio);
		audio->default_name[0] = '\0';
		follow_default(audio);
		return;
	}
	remove_sink(audio, id);
}

static const struct pw_registry_events registry_events = {
	PW_VERSION_REGISTRY_EVENTS,
	.global = on_registry_global,
	.global_remove = on_registry_global_remove,
};

// An error on the core object itself (such as -EPIPE) means the server is gone.
static void on_core_error(void *data, uint32_t id, int seq, int res, const char *message)
{
	struct ryoku_audio *audio = data;
	(void)seq;
	(void)message;
	if (id == PW_ID_CORE && res < 0)
		audio->error = res;
}

static const struct pw_core_events core_events = {
	PW_VERSION_CORE_EVENTS,
	.error = on_core_error,
};

// client.conf loads modules a plain watcher never uses. module-rt is the
// costly one: it starts its own "module-rt" thread to ask RTKit for realtime
// priority, which a volume indicator does not need. The others are for
// exporting nodes and devices or session-manager objects, which the shell
// never does; skipping them keeps their libraries out of memory. Node and
// metadata proxies only need protocol-native and module-metadata, which stay.
// pw_context_new takes ownership of the returned properties.
static struct pw_properties *context_properties(void)
{
	return pw_properties_new(
		"module.rt", "false",
		"module.client-node", "false",
		"module.client-device", "false",
		"module.adapter", "false",
		"module.session-manager", "false",
		NULL);
}

struct ryoku_audio *ryoku_audio_open(int *error_out)
{
	pw_init(NULL, NULL);
	// A failing PipeWire call leaves its reason in errno.
	errno = 0;
	struct ryoku_audio *audio = calloc(1, sizeof(*audio));
	if (audio == NULL) {
		*error_out = -ENOMEM;
		pw_deinit();
		return NULL;
	}
	audio->metadata_id = SPA_ID_INVALID;
	audio->node_id = SPA_ID_INVALID;
	audio->channels = DEFAULT_CHANNELS;

	audio->loop = pw_loop_new(NULL);
	if (audio->loop == NULL)
		goto failed;
	// The loop runs on this thread only, from the shell's own poll.
	pw_loop_enter(audio->loop);
	audio->context = pw_context_new(audio->loop, context_properties(), 0);
	if (audio->context == NULL)
		goto failed;
	audio->core = pw_context_connect(audio->context, NULL, 0);
	if (audio->core == NULL)
		goto failed;
	pw_core_add_listener(audio->core, &audio->core_listener, &core_events, audio);
	audio->registry = pw_core_get_registry(audio->core, PW_VERSION_REGISTRY, 0);
	if (audio->registry == NULL)
		goto failed;
	pw_registry_add_listener(audio->registry, &audio->registry_listener, &registry_events, audio);
	return audio;

failed:
	*error_out = errno != 0 ? -errno : -EIO;
	ryoku_audio_close(audio);
	return NULL;
}

int ryoku_audio_fd(const struct ryoku_audio *audio)
{
	return pw_loop_get_fd(audio->loop);
}

int ryoku_audio_dispatch(struct ryoku_audio *audio)
{
	if (audio->error != 0)
		return audio->error;
	int result = pw_loop_iterate(audio->loop, 0);
	if (result < 0 && result != -EINTR)
		return result;
	return audio->error;
}

// Fills the reading's device list from the sinks seen so far.
static void list_sinks(const struct ryoku_audio *audio, struct ryoku_audio_reading *out)
{
	out->sink_count = 0;
	for (size_t index = 0; index < audio->sink_count && index < RYOKU_AUDIO_LISTED_SINKS; index++) {
		struct ryoku_audio_sink *listed = &out->sinks[out->sink_count++];
		memcpy(listed->description, audio->sinks[index].description, sizeof(listed->description));
		listed->is_default = audio->default_name[0] != '\0' &&
				strcmp(audio->sinks[index].name, audio->default_name) == 0;
	}
}

bool ryoku_audio_take_changed(struct ryoku_audio *audio, struct ryoku_audio_reading *out)
{
	*out = audio->reading;
	list_sinks(audio, out);
	bool changed = audio->changed;
	audio->changed = false;
	return changed;
}

// Also frees a half-opened `audio` from ryoku_audio_open.
void ryoku_audio_close(struct ryoku_audio *audio)
{
	unbind_node(audio);
	unbind_metadata(audio);
	if (audio->registry != NULL) {
		spa_hook_remove(&audio->registry_listener);
		pw_proxy_destroy((struct pw_proxy *)audio->registry);
	}
	if (audio->core != NULL) {
		spa_hook_remove(&audio->core_listener);
		pw_core_disconnect(audio->core);
	}
	if (audio->context != NULL)
		pw_context_destroy(audio->context);
	if (audio->loop != NULL) {
		pw_loop_leave(audio->loop);
		pw_loop_destroy(audio->loop);
	}
	free(audio);
	pw_deinit();
}
