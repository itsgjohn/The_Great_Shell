// SPDX-License-Identifier: GPL-3.0-or-later
//! One value moving from `from` to `to` over a fixed time with an easing
//! curve. Plain data without clocks: the caller passes the time, so tests
//! need no waiting.

const std = @import("std");
const easing = @import("easing.zig");

/// A value on its way from `from` to `to`.
pub const Tween = struct {
    from: f32,
    to: f32,
    /// When it started, in milliseconds on the monotonic clock.
    start_ms: i64,
    /// 0 means it is at `to` straight away.
    duration_ms: u32,
    curve: easing.Curve,

    /// The value at `now_ms`: `from` before the start, `to` once done.
    pub fn valueAt(self: Tween, now_ms: i64) f32 {
        if (self.done(now_ms)) return self.to;
        const elapsed: f32 = @floatFromInt(@max(now_ms - self.start_ms, 0));
        const duration: f32 = @floatFromInt(self.duration_ms);
        const eased = self.curve.at(elapsed / duration);
        return self.from + (self.to - self.from) * eased;
    }

    /// True once the whole duration has passed.
    pub fn done(self: Tween, now_ms: i64) bool {
        return now_ms - self.start_ms >= self.duration_ms;
    }
};

const testing = std.testing;

test "a tween runs from its start value to its end value" {
    const tween = Tween{ .from = 10, .to = 20, .start_ms = 1000, .duration_ms = 100, .curve = easing.linear };
    try testing.expectEqual(@as(f32, 10), tween.valueAt(1000));
    try testing.expectApproxEqAbs(@as(f32, 15), tween.valueAt(1050), 0.01);
    try testing.expect(!tween.done(1099));
    try testing.expect(tween.done(1100));
    try testing.expectEqual(@as(f32, 20), tween.valueAt(5000));
}

test "a tween can run downwards" {
    const tween = Tween{ .from = 1, .to = 0, .start_ms = 0, .duration_ms = 200, .curve = easing.linear };
    try testing.expectApproxEqAbs(@as(f32, 0.75), tween.valueAt(50), 0.01);
}

test "a tween without duration is done at once" {
    const tween = Tween{ .from = 0, .to = 1, .start_ms = 50, .duration_ms = 0, .curve = easing.standard };
    try testing.expect(tween.done(50));
    try testing.expectEqual(@as(f32, 1), tween.valueAt(50));
}
