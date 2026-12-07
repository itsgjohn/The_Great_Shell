// SPDX-License-Identifier: GPL-3.0-or-later
//! Local wall-clock time as text. The only file that touches C time functions,
//! because the standard library cannot convert to a time zone.

const std = @import("std");
const c = @import("time_c");

/// Room for "HH:MM:SS" plus the terminating zero `strftime` writes.
pub const buffer_capacity = 16;

/// Room for a long date such as "Wednesday, 30 September" and the zero.
pub const date_buffer_capacity = 64;

const minutes_format = "%H:%M";
const seconds_format = "%H:%M:%S";
const date_format = "%A, %-d %B";

/// Errors from formatting a time.
pub const Error = error{ TimeUnavailable, BufferTooSmall };

/// Writes the current local time, "HH:MM" or "HH:MM:SS", into `buffer` and
/// returns the used part of it.
pub fn formatNow(buffer: []u8, with_seconds: bool) Error![]const u8 {
    const now = c.time(null);
    if (now == -1) return error.TimeUnavailable;
    return formatTime(@intCast(now), buffer, with_seconds);
}

/// Like `formatNow` for the given Unix time (seconds since 1970-01-01 UTC).
pub fn format(epoch_seconds: i64, buffer: []u8, with_seconds: bool) Error![]const u8 {
    return formatTime(@intCast(epoch_seconds), buffer, with_seconds);
}

/// Writes the current local date, such as "Saturday, 2 January", into
/// `buffer` and returns the used part of it.
pub fn formatDateNow(buffer: []u8) Error![]const u8 {
    const now = c.time(null);
    if (now == -1) return error.TimeUnavailable;
    return formatDate(@intCast(now), buffer);
}

/// Like `formatDateNow` for the given Unix time.
pub fn formatDate(epoch_seconds: i64, buffer: []u8) Error![]const u8 {
    return formatWith(@intCast(epoch_seconds), buffer, date_format);
}

/// Formats the Unix time `epoch_seconds` in the local zone with the
/// `strftime` pattern `pattern` into `buffer`; for user-chosen patterns such
/// as screenshot file names. An empty result counts as too small.
pub fn formatPattern(epoch_seconds: i64, buffer: []u8, pattern: [:0]const u8) Error![]const u8 {
    return formatWith(@intCast(epoch_seconds), buffer, pattern);
}

/// Like `formatPattern` for the current time.
pub fn formatPatternNow(buffer: []u8, pattern: [:0]const u8) Error![]const u8 {
    const now = c.time(null);
    if (now == -1) return error.TimeUnavailable;
    return formatWith(@intCast(now), buffer, pattern);
}

/// The wall-clock reading of a moment, in the local time zone.
pub const Parts = struct {
    /// 0 to 23.
    hour: u32,
    /// 0 to 59.
    minute: u32,
    /// 0 to 60 (a leap second).
    second: u32,
};

/// The current local hour, minute and second.
pub fn partsNow() Error!Parts {
    const now = c.time(null);
    if (now == -1) return error.TimeUnavailable;
    return partsAt(@intCast(now));
}

/// Like `partsNow` for the given Unix time.
pub fn partsAt(epoch_seconds: i64) Error!Parts {
    var seconds: c.time_t = @intCast(epoch_seconds);
    var broken_down: c.struct_tm = undefined;
    if (c.localtime_r(&seconds, &broken_down) == null) return error.TimeUnavailable;
    return .{
        .hour = @intCast(broken_down.tm_hour),
        .minute = @intCast(broken_down.tm_min),
        .second = @intCast(broken_down.tm_sec),
    };
}

fn formatTime(epoch_seconds: c.time_t, buffer: []u8, with_seconds: bool) Error![]const u8 {
    return formatWith(epoch_seconds, buffer, if (with_seconds) seconds_format else minutes_format);
}

fn formatWith(epoch_seconds: c.time_t, buffer: []u8, pattern: [:0]const u8) Error![]const u8 {
    var seconds = epoch_seconds;
    var broken_down: c.struct_tm = undefined;
    if (c.localtime_r(&seconds, &broken_down) == null) return error.TimeUnavailable;

    const length = c.strftime(buffer.ptr, buffer.len, pattern.ptr, &broken_down);
    // strftime returns 0 when the result did not fit.
    if (length == 0) return error.BufferTooSmall;
    return buffer[0..length];
}

// Fixes the zone to UTC so the tests give the same answer on every machine.
fn useUtc() void {
    _ = c.setenv("TZ", "UTC", 1);
    c.tzset();
}

test "a known moment formats as 24 hour time" {
    useUtc();
    var buffer: [buffer_capacity]u8 = undefined;
    // 2021-01-02 03:04:05 UTC.
    const epoch = 1609556645;
    try std.testing.expectEqualStrings("03:04", try format(epoch, &buffer, false));
    try std.testing.expectEqualStrings("03:04:05", try format(epoch, &buffer, true));
}

test "a known moment splits into parts" {
    useUtc();
    const parts = try partsAt(1609556645);
    try std.testing.expectEqual(@as(u32, 3), parts.hour);
    try std.testing.expectEqual(@as(u32, 4), parts.minute);
    try std.testing.expectEqual(@as(u32, 5), parts.second);
}

test "a user pattern formats a known moment" {
    useUtc();
    var buffer: [date_buffer_capacity]u8 = undefined;
    try std.testing.expectEqualStrings("shot-20210102-030405.png", try formatPattern(1609556645, &buffer, "shot-%Y%m%d-%H%M%S.png"));
}

test "a known moment formats as a long date" {
    useUtc();
    var buffer: [date_buffer_capacity]u8 = undefined;
    try std.testing.expectEqualStrings("Saturday, 2 January", try formatDate(1609556645, &buffer));
}

test "the current time has the expected shape" {
    var buffer: [buffer_capacity]u8 = undefined;
    const minutes = try formatNow(&buffer, false);
    try std.testing.expectEqual(@as(usize, 5), minutes.len);
    try std.testing.expectEqual(@as(u8, ':'), minutes[2]);
    const seconds = try formatNow(&buffer, true);
    try std.testing.expectEqual(@as(usize, 8), seconds.len);
}

test "a buffer that is too small is reported" {
    var buffer: [3]u8 = undefined;
    try std.testing.expectError(error.BufferTooSmall, format(0, &buffer, false));
}
