// SPDX-License-Identifier: GPL-3.0-or-later
//! Changes the volume with a PipeWire connection made just for it, for
//! `ryoku-shell volume ...` when no connection is open (the OSD is off and no
//! bar shows `audio`). It waits for PipeWire to describe the default sink,
//! sends the change, then waits for PipeWire to report it, so the change is
//! really delivered before the connection closes.

const std = @import("std");
const posix = std.posix;
const PipeWireClient = @import("pipewire_client.zig").PipeWireClient;
const Reading = @import("audio_state.zig").Reading;
const audio_state = @import("audio_state.zig");
const osd_commands = @import("../osd/osd_commands.zig");
const nowMs = @import("../anim/monotonic.zig").nowMs;

/// How long PipeWire may take to describe the default sink.
const sink_wait_ms: i64 = 1000;
/// How long PipeWire may take to report the change back.
const confirm_wait_ms: i64 = 300;

pub const OneShotError = error{ NoPipeWire, NoSink, ConnectionLost };

/// Applies `change` to the default sink and returns the level it ended at.
pub fn apply(change: osd_commands.Change) OneShotError!osd_commands.Level {
    const client = PipeWireClient.open() catch return error.NoPipeWire;
    defer client.close();
    const current = try waitForSink(client);
    const wanted = osd_commands.volumeAfter(current, change);
    sendChange(client, current, wanted);
    if (std.meta.eql(current, wanted)) return wanted;
    // The report may be slow or rounded differently; the request still went out.
    return waitForLevel(client, wanted) orelse wanted;
}

/// Sends what differs between `current` and `wanted` to the default sink.
pub fn sendChange(client: PipeWireClient, current: osd_commands.Level, wanted: osd_commands.Level) void {
    if (wanted.percent != current.percent) client.setVolume(audio_state.linearFromPercent(wanted.percent));
    if (wanted.muted != current.muted) client.setMuted(wanted.muted);
}

/// The level of a reading, with a boost shown as 100 (the commands stop there).
pub fn levelOf(reading: Reading) osd_commands.Level {
    return .{ .percent = @intCast(@min(reading.percent, 100)), .muted = reading.muted };
}

fn waitForSink(client: PipeWireClient) OneShotError!osd_commands.Level {
    const deadline = nowMs() + sink_wait_ms;
    while (try nextReading(client, deadline)) |reading| {
        if (reading.available) return levelOf(reading);
    }
    return error.NoSink;
}

fn waitForLevel(client: PipeWireClient, wanted: osd_commands.Level) ?osd_commands.Level {
    const deadline = nowMs() + confirm_wait_ms;
    while (nextReading(client, deadline) catch return null) |reading| {
        if (reading.available and std.meta.eql(levelOf(reading), wanted)) return wanted;
    }
    return null;
}

// Waits for the next changed reading; null once `deadline` (ms) has passed.
fn nextReading(client: PipeWireClient, deadline: i64) OneShotError!?Reading {
    while (true) {
        const left = deadline - nowMs();
        if (left <= 0) return null;
        var slots = [_]posix.pollfd{client.pollFd()};
        _ = posix.poll(&slots, @intCast(left)) catch return error.ConnectionLost;
        if (slots[0].revents == 0) continue;
        client.dispatch() catch return error.ConnectionLost;
        const raw = client.takeChanged() orelse continue;
        return Reading.fromRaw(raw);
    }
}
