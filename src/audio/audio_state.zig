// SPDX-License-Identifier: GPL-3.0-or-later
//! What the bar knows about audio: whether PipeWire has a default sink, its
//! volume as a percent (on the cubic scale `wpctl` shows) and whether it is
//! muted, and which icon and text show that. No PipeWire here, so it can be
//! tested alone.

const std = @import("std");
const pipewire_client = @import("pipewire_client.zig");
const RawReading = pipewire_client.RawReading;

/// Below this percent the icon shows a quieter speaker.
pub const quiet_percent: u16 = 50;
/// The percent shown for full volume.
pub const full_percent: u16 = 100;

/// The linear channel volume PipeWire stores for a percent: the cube of the
/// percent's fraction, the inverse of `Reading.fromRaw`.
pub fn linearFromPercent(percent: u8) f32 {
    const fraction = @as(f32, @floatFromInt(percent)) / @as(f32, full_percent);
    return fraction * fraction * fraction;
}
/// PipeWire allows boosting past 100 %; the text stops at this.
pub const max_percent: u16 = 999;
/// Longest text `percentText` writes ("999%").
pub const text_capacity = 4;
/// Longest text `describe` writes ("999% muted").
pub const description_capacity = 16;

/// How many output devices the popout lists.
pub const listed_sinks = pipewire_client.listed_sinks;

/// One output device in the popout's list.
pub const Sink = struct {
    /// Zero-padded text.
    description: [pipewire_client.description_capacity]u8 = @splat(0),
    is_default: bool = false,

    /// The device's name without the padding. Points into `self`.
    pub fn text(self: *const Sink) []const u8 {
        const length = std.mem.indexOfScalar(u8, &self.description, 0) orelse self.description.len;
        return self.description[0..length];
    }
};

/// One look at the default sink. Compared as a whole to see whether it changed.
pub const Reading = struct {
    /// False without PipeWire or a default sink; the module then shows the
    /// off icon and no percent.
    available: bool = false,
    percent: u16 = 0,
    muted: bool = false,
    /// The output devices, for the popout.
    sink_count: u8 = 0,
    sinks: [listed_sinks]Sink = @splat(.{}),

    /// Turns PipeWire's linear channel volume into the percent `wpctl`
    /// shows: PipeWire stores volume cubed, so the cube root is what a
    /// person hears as linear.
    pub fn fromRaw(raw: RawReading) Reading {
        var reading: Reading = .{ .sink_count = raw.sink_count };
        for (raw.sinks[0..raw.sink_count], reading.sinks[0..raw.sink_count]) |from, *to| {
            to.* = .{ .description = from.description, .is_default = from.is_default };
        }
        if (!raw.has_sink) return reading;
        reading.available = true;
        reading.percent = percentFrom(raw.volume);
        reading.muted = raw.muted;
        return reading;
    }

    /// The default output device, if the list has one.
    pub fn defaultSink(self: *const Reading) ?*const Sink {
        for (self.sinks[0..self.sink_count]) |*sink| {
            if (sink.is_default) return sink;
        }
        return null;
    }

    /// True when `other` differs in what the bar shows or logs; the device
    /// list alone does not count.
    pub fn sameLevel(self: Reading, other: Reading) bool {
        return self.available == other.available and self.percent == other.percent and self.muted == other.muted;
    }

    fn percentFrom(volume: f32) u16 {
        if (!(volume > 0)) return 0;
        const percent = @round(std.math.cbrt(volume) * @as(f32, full_percent));
        if (percent >= max_percent) return max_percent;
        return @intFromFloat(percent);
    }

    /// The Material Icons name that shows this reading.
    pub fn iconName(self: Reading) []const u8 {
        if (!self.available or self.muted) return "volume_off";
        if (self.percent == 0) return "volume_mute";
        if (self.percent < quiet_percent) return "volume_down";
        return "volume_up";
    }

    /// Writes the volume as text such as `30%` into `buffer`.
    pub fn percentText(self: Reading, buffer: *[text_capacity]u8) []const u8 {
        return std.fmt.bufPrint(buffer, "{d}%", .{self.percent}) catch unreachable;
    }

    /// Writes the reading for the log, such as `30%` or `30% muted`, into
    /// `buffer`; `no sink` without one.
    pub fn describe(self: Reading, buffer: *[description_capacity]u8) []const u8 {
        if (!self.available) return "no sink";
        const muted_text = if (self.muted) " muted" else "";
        return std.fmt.bufPrint(buffer, "{d}%{s}", .{ self.percent, muted_text }) catch unreachable;
    }
};

test "the volume is shown on the cubic scale" {
    const reading = Reading.fromRaw(.{ .has_sink = true, .volume = 0.027 });
    try std.testing.expectEqual(@as(u16, 30), reading.percent);
    try std.testing.expectEqual(@as(u16, 100), Reading.fromRaw(.{ .has_sink = true, .volume = 1.0 }).percent);
    try std.testing.expectEqual(@as(u16, 0), Reading.fromRaw(.{ .has_sink = true, .volume = 0 }).percent);
    try std.testing.expectEqual(max_percent, Reading.fromRaw(.{ .has_sink = true, .volume = 5000 }).percent);
}

test "no sink means unavailable" {
    const reading = Reading.fromRaw(.{ .has_sink = false, .volume = 1.0, .muted = true });
    try std.testing.expectEqual(Reading{}, reading);
    try std.testing.expectEqualStrings("volume_off", reading.iconName());
}

test "the icon follows volume and mute" {
    try std.testing.expectEqualStrings("volume_up", (Reading{ .available = true, .percent = 80 }).iconName());
    try std.testing.expectEqualStrings("volume_down", (Reading{ .available = true, .percent = 30 }).iconName());
    try std.testing.expectEqualStrings("volume_mute", (Reading{ .available = true, .percent = 0 }).iconName());
    try std.testing.expectEqualStrings("volume_off", (Reading{ .available = true, .percent = 80, .muted = true }).iconName());
}

test "the reading is described for the log" {
    var buffer: [description_capacity]u8 = undefined;
    try std.testing.expectEqualStrings("30%", (Reading{ .available = true, .percent = 30 }).describe(&buffer));
    try std.testing.expectEqualStrings("999% muted", (Reading{ .available = true, .percent = 999, .muted = true }).describe(&buffer));
    try std.testing.expectEqualStrings("no sink", (Reading{}).describe(&buffer));
    var text_buffer: [text_capacity]u8 = undefined;
    try std.testing.expectEqualStrings("999%", (Reading{ .percent = 999 }).percentText(&text_buffer));
}

test "a percent goes to PipeWire cubed and comes back the same" {
    for ([_]u8{ 0, 1, 30, 50, 99, 100 }) |percent| {
        const back = Reading.fromRaw(.{ .has_sink = true, .volume = linearFromPercent(percent) });
        try std.testing.expectEqual(@as(u16, percent), back.percent);
    }
}

test "the device list is kept and the default is found" {
    var raw: RawReading = .{ .sink_count = 2 };
    @memcpy(raw.sinks[0].description[0..6], "Laptop");
    @memcpy(raw.sinks[1].description[0..7], "Headset");
    raw.sinks[1].is_default = true;
    const reading = Reading.fromRaw(raw);
    try std.testing.expectEqualStrings("Headset", reading.defaultSink().?.text());
    try std.testing.expectEqualStrings("Laptop", reading.sinks[0].text());
    try std.testing.expect(reading.sameLevel(.{}));
    try std.testing.expect(!std.meta.eql(reading, Reading{}));
}
