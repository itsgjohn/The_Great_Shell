// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks audio into the loop: one slot for the PipeWire loop's fd, connected
//! only while a bar shows `audio` or the OSD is on, and the default sink's
//! volume and mute handed to the bars (and the OSD) when they change. Also
//! runs the `volume` commands.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const PipeWireClient = @import("../audio/pipewire_client.zig").PipeWireClient;
const Reading = @import("../audio/audio_state.zig").Reading;
const audio_state = @import("../audio/audio_state.zig");
const poll_slot = @import("poll_slot.zig");
const osd_commands = @import("../osd/osd_commands.zig");
const volume_one_shot = @import("../audio/volume_one_shot.zig");
const RequestRouter = @import("request_router.zig").RequestRouter;

const log = std.log.scoped(.audio);

/// The audio indicator as a loop source (see `sources.zig` for the shape).
pub const AudioSource = struct {
    /// Poll slots this source needs: the PipeWire loop.
    pub const slot_count = 1;

    client: ?PipeWireClient = null,
    /// What the bars were last shown; unavailable while not connected.
    reading: Reading = .{},
    /// Set when the volume or mute changed, until `leaveRequests` says so.
    level_changed: bool = false,
    /// True while the open control centre shows the volume.
    controls_wants_audio: bool = false,

    /// Connects to PipeWire while the config shows `audio` or the OSD is on,
    /// else disconnects.
    pub fn sync(self: *AudioSource, config: *const schema.Config) void {
        if (!config.bar.shows(.audio) and !config.osd.enabled and !self.controls_wants_audio) return self.close();
        if (self.client != null) return;
        // Not an error: the module shows the off icon until a reload finds one.
        self.client = PipeWireClient.open() catch {
            log.info("audio: no pipewire", .{});
            return;
        };
    }

    /// Takes whether the control centre needs PipeWire and connects or
    /// disconnects to match.
    pub fn wantForControls(self: *AudioSource, wanted: bool, config: *const schema.Config) void {
        self.controls_wants_audio = wanted;
        self.sync(config);
    }

    /// Disconnects, if connected.
    pub fn close(self: *AudioSource) void {
        const client = self.client orelse return;
        client.close();
        self.client = null;
        self.reading = .{};
        self.level_changed = false;
    }

    /// Points the slot at the PipeWire loop; PipeWire's own work always
    /// wakes that fd, so `poll` may wait forever.
    pub fn setPollFds(self: *AudioSource, slots: *[slot_count]posix.pollfd) i32 {
        slots[0] = if (self.client) |client| client.pollFd() else poll_slot.empty;
        return poll_slot.wait_forever;
    }

    /// Runs PipeWire's work; true when the bars should be shown a new
    /// reading. A lost server disconnects until the next reload.
    pub fn process(self: *AudioSource, slots: *const [slot_count]posix.pollfd) bool {
        const client = self.client orelse return false;
        if (slots[0].revents == 0) return false;
        client.dispatch() catch {
            log.warn("audio: pipewire stopped", .{});
            self.close();
            return true;
        };
        const raw = client.takeChanged() orelse return false;
        return self.take(Reading.fromRaw(raw));
    }

    // Keeps and logs `reading` when it differs from the one shown.
    fn take(self: *AudioSource, reading: Reading) bool {
        if (std.meta.eql(reading, self.reading)) return false;
        // A change of the device list alone is not worth a log line.
        const level_changed = !reading.sameLevel(self.reading);
        self.reading = reading;
        if (!level_changed) return true;
        self.level_changed = true;
        var buffer: [audio_state.description_capacity]u8 = undefined;
        log.info("audio: {s}", .{reading.describe(&buffer)});
        return true;
    }

    /// Tells the others (the OSD) that the volume or mute changed.
    pub fn leaveRequests(self: *AudioSource, router: *RequestRouter) void {
        if (!self.level_changed) return;
        self.level_changed = false;
        _ = router.push(.volume_changed);
    }

    /// Sets the default sink's volume to `percent` (the popout's slider).
    pub fn setVolume(self: *AudioSource, percent: u8) void {
        const client = self.client orelse return;
        log.info("audio: set volume {d}%", .{percent});
        client.setVolume(audio_state.linearFromPercent(percent));
    }

    /// Flips the default sink's mute (the popout's switch).
    pub fn toggleMute(self: *AudioSource) void {
        const client = self.client orelse return;
        const muted = !self.reading.muted;
        log.info("audio: set mute {s}", .{if (muted) "on" else "off"});
        client.setMuted(muted);
    }

    /// Makes listed output device number `index` the default (the popout's list).
    pub fn setDefaultSink(self: *AudioSource, index: u8) void {
        const client = self.client orelse return;
        if (index >= self.reading.sink_count) return;
        log.info("audio: set default {s}", .{self.reading.sinks[index].text()});
        _ = client.setDefaultSink(index);
    }

    /// Runs a `volume` command and returns the level it leaves. With a
    /// connection open the change is sent and the reply is the level asked
    /// for (PipeWire's report then reaches the OSD like any other change);
    /// without one, a connection is made just for this.
    pub fn changeVolume(self: *AudioSource, change: osd_commands.Change) volume_one_shot.OneShotError!osd_commands.Level {
        const client = self.client orelse return volume_one_shot.apply(change);
        if (!self.reading.available) return error.NoSink;
        const current = volume_one_shot.levelOf(self.reading);
        const wanted = osd_commands.volumeAfter(current, change);
        log.info("audio: command volume {d}%{s}", .{ wanted.percent, if (wanted.muted) " muted" else "" });
        volume_one_shot.sendChange(client, current, wanted);
        return wanted;
    }

    /// Hands the bars the default sink's reading.
    pub fn show(self: *const AudioSource, bars: *BarSet) void {
        bars.update(.{ .audio = self.reading });
    }
};

test "the default config leaves the audio slot unused" {
    var source = AudioSource{};
    defer source.close();
    var slots: [AudioSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    const config = schema.Config{};

    source.sync(&config);

    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    try std.testing.expectEqual(poll_slot.unused_fd, slots[0].fd);
    try std.testing.expect(!source.process(&slots));
}

test "only a changed reading is taken" {
    var source = AudioSource{};
    try std.testing.expect(source.take(.{ .available = true, .percent = 30 }));
    try std.testing.expect(!source.take(.{ .available = true, .percent = 30 }));
    try std.testing.expect(source.take(.{ .available = true, .percent = 30, .muted = true }));
}

test "a change of the device list alone is taken" {
    var source = AudioSource{};
    try std.testing.expect(source.take(.{ .available = true, .percent = 30 }));
    var listed = Reading{ .available = true, .percent = 30, .sink_count = 1 };
    listed.sinks[0].is_default = true;
    try std.testing.expect(source.take(listed));
}
