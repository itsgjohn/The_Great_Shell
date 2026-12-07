// SPDX-License-Identifier: GPL-3.0-or-later
//! The maths between a backlight's raw number (0..max_brightness, whatever
//! range the driver picked) and the percent people think in. Pure, so it is
//! tested alone.

const std = @import("std");

/// The most a percent can be.
pub const full_percent: u8 = 100;
/// Lowest raw value ever written: 0 turns many panels fully off, and the
/// user could not see to turn them back on.
pub const min_raw: u32 = 1;

/// The percent for `raw` out of `max`, rounded to the nearest. A backlight
/// without a range (`max` 0) reads as 0.
pub fn percentFromRaw(raw: u32, max: u32) u8 {
    if (max == 0) return 0;
    const scaled = (@as(u64, raw) * full_percent + max / 2) / max;
    return @intCast(@min(scaled, full_percent));
}

/// The raw value for `percent` out of `max`, rounded to the nearest and never
/// below `min_raw` (nor above `max`).
pub fn rawFromPercent(percent: u8, max: u32) u32 {
    const shown = @min(percent, full_percent);
    const scaled: u32 = @intCast((@as(u64, shown) * max + full_percent / 2) / full_percent);
    return std.math.clamp(scaled, @min(min_raw, max), max);
}

test "raw values round to the nearest percent" {
    try std.testing.expectEqual(@as(u8, 50), percentFromRaw(128, 255));
    try std.testing.expectEqual(@as(u8, 100), percentFromRaw(255, 255));
    try std.testing.expectEqual(@as(u8, 0), percentFromRaw(0, 255));
    try std.testing.expectEqual(@as(u8, 0), percentFromRaw(5, 0));
}

test "a raw value above the maximum still reads as 100" {
    try std.testing.expectEqual(@as(u8, 100), percentFromRaw(900, 255));
}

test "percent to raw uses the driver's range" {
    try std.testing.expectEqual(@as(u32, 102), rawFromPercent(40, 255));
    try std.testing.expectEqual(@as(u32, 255), rawFromPercent(100, 255));
    try std.testing.expectEqual(@as(u32, 255), rawFromPercent(200, 255));
}

test "zero percent never switches the light off" {
    try std.testing.expectEqual(min_raw, rawFromPercent(0, 255));
    try std.testing.expectEqual(@as(u32, 0), rawFromPercent(0, 0));
}

test "a percent survives the trip to raw and back for common ranges" {
    const ranges = [_]u32{ 100, 255, 1000, 7500, 96000 };
    for (ranges) |max| {
        var percent: u8 = 1;
        while (percent <= full_percent) : (percent += 1) {
            try std.testing.expectEqual(percent, percentFromRaw(rawFromPercent(percent, max), max));
        }
    }
}
