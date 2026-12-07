// SPDX-License-Identifier: GPL-3.0-or-later
//! Slows down guessing: after a few wrong passwords in a row, the next try
//! has to wait a while. A correct password resets the count.

const std = @import("std");

/// Wrong passwords allowed in a row before tries are slowed down.
pub const failures_before_delay = 3;
/// How long the next try waits once the limit is reached.
pub const retry_delay_ms = 5_000;

/// The count of wrong passwords and when the next try is allowed.
pub const FailureDelay = struct {
    failures: u32 = 0,
    /// Monotonic time before which no try is allowed; null when free.
    blocked_until_ms: ?i64 = null,

    /// Counts a wrong password at `now_ms`; from the limit on, every one
    /// blocks the next try for `retry_delay_ms`.
    pub fn recordFailure(self: *FailureDelay, now_ms: i64) void {
        self.failures += 1;
        if (self.failures >= failures_before_delay) self.blocked_until_ms = now_ms + retry_delay_ms;
    }

    /// Milliseconds until the next try is allowed, or null when it is
    /// allowed now.
    pub fn waitLeftMs(self: *const FailureDelay, now_ms: i64) ?i64 {
        const until = self.blocked_until_ms orelse return null;
        if (now_ms >= until) return null;
        return until - now_ms;
    }

    /// Forgets the wrong passwords, after a correct one.
    pub fn reset(self: *FailureDelay) void {
        self.* = .{};
    }
};

const testing = std.testing;

test "the first wrong passwords do not slow anything down" {
    var delay = FailureDelay{};
    for (0..failures_before_delay - 1) |_| delay.recordFailure(1000);
    try testing.expectEqual(@as(?i64, null), delay.waitLeftMs(1000));
}

test "reaching the limit blocks the next try for the delay" {
    var delay = FailureDelay{};
    for (0..failures_before_delay) |_| delay.recordFailure(1000);
    try testing.expectEqual(@as(?i64, retry_delay_ms), delay.waitLeftMs(1000));
    try testing.expectEqual(@as(?i64, 1), delay.waitLeftMs(1000 + retry_delay_ms - 1));
    try testing.expectEqual(@as(?i64, null), delay.waitLeftMs(1000 + retry_delay_ms));
    delay.recordFailure(9000);
    try testing.expectEqual(@as(?i64, retry_delay_ms), delay.waitLeftMs(9000));
}

test "a reset forgets the failures" {
    var delay = FailureDelay{};
    for (0..failures_before_delay) |_| delay.recordFailure(0);
    delay.reset();
    try testing.expectEqual(@as(?i64, null), delay.waitLeftMs(0));
    try testing.expectEqual(@as(u32, 0), delay.failures);
}
