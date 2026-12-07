// SPDX-License-Identifier: GPL-3.0-or-later
//! The Zig face of the PipeWire shim (pipewire_shim.c): connect, hand the
//! loop's fd to `poll`, run PipeWire's work, and take the default sink's
//! volume and mute when they change. No other file touches `audio_c`.

const std = @import("std");
const posix = std.posix;
const c = @import("audio_c");

/// How many output devices a reading lists, and the longest description kept.
pub const listed_sinks = c.RYOKU_AUDIO_LISTED_SINKS;
pub const description_capacity = c.RYOKU_AUDIO_DESCRIPTION_CAPACITY;

/// One output device as PipeWire describes it.
pub const RawSink = struct {
    /// Zero-padded text.
    description: [description_capacity]u8 = @splat(0),
    is_default: bool = false,
};

/// The default sink as PipeWire describes it, before it is turned into
/// what the bar shows (see `audio_state.zig`).
pub const RawReading = struct {
    has_sink: bool = false,
    /// Average linear channel volume; 1.0 is full volume.
    volume: f32 = 0,
    muted: bool = false,
    sink_count: u8 = 0,
    sinks: [listed_sinks]RawSink = @splat(.{}),
};

/// One connection to the PipeWire server.
pub const PipeWireClient = struct {
    handle: *c.ryoku_audio,

    /// Connects to the PipeWire server. Fails with `error.NoPipeWire` when
    /// there is none. Close it with `close`.
    pub fn open() error{NoPipeWire}!PipeWireClient {
        var error_code: c_int = 0;
        const handle = c.ryoku_audio_open(&error_code) orelse return error.NoPipeWire;
        return .{ .handle = handle };
    }

    /// Disconnects; the client must not be used afterwards.
    pub fn close(self: PipeWireClient) void {
        c.ryoku_audio_close(self.handle);
    }

    /// The fd `poll` waits on; readable when `dispatch` has work.
    pub fn pollFd(self: PipeWireClient) posix.pollfd {
        return .{ .fd = c.ryoku_audio_fd(self.handle), .events = posix.POLL.IN, .revents = 0 };
    }

    /// Runs PipeWire's pending work without waiting. Fails with
    /// `error.ConnectionLost` once the server has gone.
    pub fn dispatch(self: PipeWireClient) error{ConnectionLost}!void {
        if (c.ryoku_audio_dispatch(self.handle) < 0) return error.ConnectionLost;
    }

    /// The default sink's reading when it changed since the last call, else null.
    pub fn takeChanged(self: PipeWireClient) ?RawReading {
        var raw: c.ryoku_audio_reading = undefined;
        if (!c.ryoku_audio_take_changed(self.handle, &raw)) return null;
        var reading: RawReading = .{
            .has_sink = raw.has_sink,
            .volume = raw.volume,
            .muted = raw.muted,
            .sink_count = @intCast(@min(raw.sink_count, listed_sinks)),
        };
        for (raw.sinks[0..reading.sink_count], reading.sinks[0..reading.sink_count]) |from, *to| {
            to.* = .{ .description = from.description, .is_default = from.is_default };
        }
        return reading;
    }

    /// Sets the default sink's volume; `volume` is linear (1.0 is 100 %
    /// before the cubic scale). PipeWire reports the new value back.
    pub fn setVolume(self: PipeWireClient, volume: f32) void {
        c.ryoku_audio_set_volume(self.handle, volume);
    }

    /// Mutes or unmutes the default sink.
    pub fn setMuted(self: PipeWireClient, muted: bool) void {
        c.ryoku_audio_set_mute(self.handle, muted);
    }

    /// Makes listed sink number `index` the default; false when it is gone.
    pub fn setDefaultSink(self: PipeWireClient, index: u32) bool {
        return c.ryoku_audio_set_default(self.handle, index);
    }
};

test "a missing PipeWire server is reported, not crashed on" {
    // PipeWire takes an absolute socket path here; nothing listens on this one.
    // setenv changes only this test process, and only PipeWire reads the name.
    _ = setenv("PIPEWIRE_REMOTE", "/nonexistent/ryoku-test-pipewire-0", 1);
    try std.testing.expectError(error.NoPipeWire, PipeWireClient.open());
}

extern "c" fn setenv(name: [*:0]const u8, value: [*:0]const u8, overwrite: c_int) c_int;
