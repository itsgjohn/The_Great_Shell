// SPDX-License-Identifier: GPL-3.0-or-later
//! How long a notification stays up: the timer rule in one pure function.

const std = @import("std");
const Urgency = @import("notification.zig").Urgency;

/// Milliseconds until the notification expires, or null when it stays until
/// dismissed. Critical urgency and a sender timeout of 0 persist; -1 (or any
/// other negative) takes `default_ms`; a positive timeout is capped by it.
pub fn timeoutMs(urgency: Urgency, sender_timeout_ms: i32, default_ms: u32) ?u32 {
    if (urgency == .critical) return null;
    if (sender_timeout_ms == 0) return null;
    if (sender_timeout_ms < 0) return default_ms;
    return @min(default_ms, @as(u32, @intCast(sender_timeout_ms)));
}

test "critical notifications persist" {
    try std.testing.expectEqual(@as(?u32, null), timeoutMs(.critical, -1, 5000));
    try std.testing.expectEqual(@as(?u32, null), timeoutMs(.critical, 1000, 5000));
}

test "a sender timeout of zero persists" {
    try std.testing.expectEqual(@as(?u32, null), timeoutMs(.normal, 0, 5000));
}

test "minus one uses the default" {
    try std.testing.expectEqual(@as(?u32, 5000), timeoutMs(.normal, -1, 5000));
    try std.testing.expectEqual(@as(?u32, 5000), timeoutMs(.low, -7, 5000));
}

test "a positive timeout is capped by the default" {
    try std.testing.expectEqual(@as(?u32, 2000), timeoutMs(.normal, 2000, 5000));
    try std.testing.expectEqual(@as(?u32, 5000), timeoutMs(.normal, 60_000, 5000));
}
