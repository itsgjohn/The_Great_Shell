// SPDX-License-Identifier: GPL-3.0-or-later
//! What the header shows about the machine: the login name (from the
//! password database, not `$USER`) and how long the system has been up
//! (from `/proc/uptime`), written as "up 3 h 12 min".

const std = @import("std");
const schema = @import("../config/schema.zig");

/// Where the kernel tells the uptime.
const uptime_path = "/proc/uptime";
/// `/proc/uptime` is two numbers on one short line.
const uptime_file_capacity = 64;

pub const seconds_per_minute = 60;
const minutes_per_hour = 60;
const hours_per_day = 24;
const seconds_per_hour = seconds_per_minute * minutes_per_hour;
const seconds_per_day = seconds_per_hour * hours_per_day;

/// Room for the longest uptime text, such as "up 10000 d 23 h".
pub const uptime_text_capacity = 32;

/// The login name of the user the shell runs as; empty when unknown.
pub fn userName() schema.Name {
    const entry = std.c.getpwuid(std.c.getuid()) orelse return .{};
    const name = entry.name orelse return .{};
    // A name too long for the header is shown as nothing rather than cut.
    return schema.Name.of(std.mem.span(name)) catch .{};
}

/// Seconds since boot, or null when `/proc/uptime` cannot be read.
pub fn readUptimeSeconds(io: std.Io) ?u64 {
    var buffer: [uptime_file_capacity]u8 = undefined;
    const text = std.Io.Dir.cwd().readFile(io, uptime_path, &buffer) catch return null;
    return parseUptime(text);
}

/// The whole seconds of the first number in `/proc/uptime`'s text.
pub fn parseUptime(text: []const u8) ?u64 {
    const end = std.mem.indexOfAny(u8, text, ". \n") orelse text.len;
    return std.fmt.parseInt(u64, text[0..end], 10) catch null;
}

/// Writes `seconds` as "up 5 min", "up 3 h 12 min" or "up 2 d 4 h" into
/// `buffer` and returns the text.
pub fn formatUptime(seconds: u64, buffer: *[uptime_text_capacity]u8) []const u8 {
    const days = seconds / seconds_per_day;
    const hours = (seconds % seconds_per_day) / seconds_per_hour;
    const minutes = (seconds % seconds_per_hour) / seconds_per_minute;
    // The buffer holds the longest a u64 can give, so printing cannot fail.
    if (days > 0) return std.fmt.bufPrint(buffer, "up {d} d {d} h", .{ days, hours }) catch unreachable;
    if (hours > 0) return std.fmt.bufPrint(buffer, "up {d} h {d} min", .{ hours, minutes }) catch unreachable;
    return std.fmt.bufPrint(buffer, "up {d} min", .{minutes}) catch unreachable;
}

/// Milliseconds until the shown minute of an uptime of `seconds` changes.
pub fn msUntilNextMinute(seconds: u64) u32 {
    const left: u32 = @intCast(seconds_per_minute - seconds % seconds_per_minute);
    return left * std.time.ms_per_s;
}

const testing = std.testing;

test "the uptime is the whole seconds of the first number" {
    try testing.expectEqual(@as(?u64, 12345), parseUptime("12345.67 54321.00\n"));
    try testing.expectEqual(@as(?u64, 7), parseUptime("7"));
    try testing.expectEqual(@as(?u64, null), parseUptime("x.5 1\n"));
    try testing.expectEqual(@as(?u64, null), parseUptime(""));
}

test "the uptime is written in the largest units" {
    var buffer: [uptime_text_capacity]u8 = undefined;
    try testing.expectEqualStrings("up 0 min", formatUptime(59, &buffer));
    try testing.expectEqualStrings("up 5 min", formatUptime(5 * 60 + 3, &buffer));
    try testing.expectEqualStrings("up 3 h 12 min", formatUptime(3 * 3600 + 12 * 60, &buffer));
    try testing.expectEqualStrings("up 2 d 4 h", formatUptime(2 * 86400 + 4 * 3600 + 59, &buffer));
    _ = formatUptime(std.math.maxInt(u64), &buffer);
}

test "the next refresh comes when the minute turns" {
    try testing.expectEqual(@as(u32, 60_000), msUntilNextMinute(120));
    try testing.expectEqual(@as(u32, 1_000), msUntilNextMinute(179));
}

test "this machine has an uptime and a user" {
    try testing.expect(readUptimeSeconds(testing.io) != null);
    try testing.expect(userName().len > 0);
}
