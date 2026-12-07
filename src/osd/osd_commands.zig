// SPDX-License-Identifier: GPL-3.0-or-later
//! The words of the `volume` and `brightness` commands (`volume up`,
//! `brightness set 40`, ...) and what each does to a level. Pure text and
//! numbers, so keybinds can rely on it and tests cover it.

const std = @import("std");

/// How much `up` and `down` move a level, in percent.
pub const step_percent: u8 = 5;
const full_percent: u8 = 100;

/// What a command asks for.
pub const Change = union(enum) {
    up,
    down,
    mute,
    set: u8,
};

/// Which command the words belong to; `mute` only exists for volume.
pub const Subject = enum { volume, brightness };

pub const volume_usage = "err usage: volume up|down|mute|set <0-100>\n";
pub const brightness_usage = "err usage: brightness up|down|set <0-100>\n";

/// A volume level as the commands see it.
pub const Level = struct {
    percent: u8,
    muted: bool = false,
};

/// Reads `argument` (`up`, `set`, ...) and `value` (the number after `set`).
/// Fails with `error.Usage` for anything else.
pub fn parse(subject: Subject, argument: ?[]const u8, value: ?[]const u8) error{Usage}!Change {
    const word = argument orelse return error.Usage;
    if (std.mem.eql(u8, word, "up")) return .up;
    if (std.mem.eql(u8, word, "down")) return .down;
    if (std.mem.eql(u8, word, "mute") and subject == .volume) return .mute;
    if (!std.mem.eql(u8, word, "set")) return error.Usage;
    const number = std.fmt.parseInt(u8, value orelse return error.Usage, 10) catch return error.Usage;
    if (number > full_percent) return error.Usage;
    return .{ .set = number };
}

/// The percent after `change`, kept between 0 and 100.
pub fn percentAfter(current: u8, change: Change) u8 {
    const shown = @min(current, full_percent);
    return switch (change) {
        .up => @min(shown + step_percent, full_percent),
        .down => shown -| step_percent,
        .set => |percent| percent,
        .mute => shown,
    };
}

/// The volume after `change`. `mute` flips the switch; the others leave it.
pub fn volumeAfter(current: Level, change: Change) Level {
    return .{
        .percent = percentAfter(current.percent, change),
        .muted = if (change == .mute) !current.muted else current.muted,
    };
}

/// The reply line for a volume: `ok 45` or `ok 45 muted`.
pub fn volumeReply(buffer: []u8, level: Level) ![]const u8 {
    const muted_text = if (level.muted) " muted" else "";
    return std.fmt.bufPrint(buffer, "ok {d}{s}\n", .{ level.percent, muted_text });
}

/// The reply line for a brightness: `ok 40`.
pub fn brightnessReply(buffer: []u8, percent: u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "ok {d}\n", .{percent});
}

test "the verbs are read" {
    try std.testing.expectEqual(Change.up, try parse(.volume, "up", null));
    try std.testing.expectEqual(Change.down, try parse(.brightness, "down", null));
    try std.testing.expectEqual(Change.mute, try parse(.volume, "mute", null));
    try std.testing.expectEqual(Change{ .set = 40 }, try parse(.brightness, "set", "40"));
}

test "bad words and numbers are a usage error" {
    try std.testing.expectError(error.Usage, parse(.volume, null, null));
    try std.testing.expectError(error.Usage, parse(.volume, "louder", null));
    try std.testing.expectError(error.Usage, parse(.brightness, "mute", null));
    try std.testing.expectError(error.Usage, parse(.volume, "set", null));
    try std.testing.expectError(error.Usage, parse(.volume, "set", "101"));
    try std.testing.expectError(error.Usage, parse(.volume, "set", "-3"));
    try std.testing.expectError(error.Usage, parse(.volume, "set", "loud"));
}

test "up and down move by the step and stop at the ends" {
    try std.testing.expectEqual(@as(u8, 45), percentAfter(40, .up));
    try std.testing.expectEqual(@as(u8, 100), percentAfter(98, .up));
    try std.testing.expectEqual(@as(u8, 35), percentAfter(40, .down));
    try std.testing.expectEqual(@as(u8, 0), percentAfter(3, .down));
    try std.testing.expectEqual(@as(u8, 100), percentAfter(150, .up));
}

test "mute flips the switch and keeps the percent" {
    const muted = volumeAfter(.{ .percent = 30 }, .mute);
    try std.testing.expectEqual(Level{ .percent = 30, .muted = true }, muted);
    try std.testing.expectEqual(Level{ .percent = 30 }, volumeAfter(muted, .mute));
    try std.testing.expect(volumeAfter(muted, .up).muted);
}

test "replies carry the new value" {
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("ok 45\n", try volumeReply(&buffer, .{ .percent = 45 }));
    try std.testing.expectEqualStrings("ok 45 muted\n", try volumeReply(&buffer, .{ .percent = 45, .muted = true }));
    try std.testing.expectEqualStrings("ok 40\n", try brightnessReply(&buffer, 40));
}
