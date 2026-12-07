// SPDX-License-Identifier: GPL-3.0-or-later
// The C side of the audio popout's controls: sets the default sink's volume
// and mute and chooses the default sink. The state they act on lives in
// pipewire_shim.c; see pipewire_shim.h.

#include "pipewire_shim.h"

// What WirePlumber reads to choose the default sink.
static const char configured_sink_key[] = "default.configured.audio.sink";
static const char json_type[] = "Spa:String:JSON";

void ryoku_audio_set_volume(struct ryoku_audio *audio, float volume)
{
	if (audio->node == NULL)
		return;
	float volumes[MAX_CHANNELS];
	uint32_t count = audio->channels < MAX_CHANNELS ? audio->channels : MAX_CHANNELS;
	for (uint32_t channel = 0; channel < count; channel++)
		volumes[channel] = volume;
	uint8_t buffer[POD_CAPACITY];
	struct spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof(buffer));
	const struct spa_pod *props = spa_pod_builder_add_object(&builder,
			SPA_TYPE_OBJECT_Props, SPA_PARAM_Props,
			SPA_PROP_channelVolumes, SPA_POD_Array(sizeof(float), SPA_TYPE_Float, count, volumes));
	pw_node_set_param(audio->node, SPA_PARAM_Props, 0, props);
}

void ryoku_audio_set_mute(struct ryoku_audio *audio, bool muted)
{
	if (audio->node == NULL)
		return;
	uint8_t buffer[POD_CAPACITY];
	struct spa_pod_builder builder = SPA_POD_BUILDER_INIT(buffer, sizeof(buffer));
	const struct spa_pod *props = spa_pod_builder_add_object(&builder,
			SPA_TYPE_OBJECT_Props, SPA_PARAM_Props,
			SPA_PROP_mute, SPA_POD_Bool(muted));
	pw_node_set_param(audio->node, SPA_PARAM_Props, 0, props);
}

bool ryoku_audio_set_default(struct ryoku_audio *audio, uint32_t index)
{
	if (audio->metadata == NULL || index >= audio->sink_count)
		return false;
	char json[JSON_CAPACITY];
	snprintf(json, sizeof(json), "{\"name\":\"%s\"}", audio->sinks[index].name);
	pw_metadata_set_property(audio->metadata, PW_ID_CORE, configured_sink_key, json_type, json);
	return true;
}
