// SPDX-License-Identifier: GPL-3.0-or-later
//! A number that glides to a new value when told to, such as a hover
//! amount or a slider position. With animation off it jumps at once.

const std = @import("std");
const Animator = @import("animator.zig").Animator;
const easing = @import("easing.zig");
const Tween = @import("tween.zig").Tween;

/// A value at rest, or on its way to a new one.
pub const Glide = struct {
    /// Where the value is, or is heading while `tween` runs.
    resting: f32 = 0,
    tween: ?Tween = null,

    /// The value at `now_ms`.
    pub fn at(self: Glide, now_ms: i64) f32 {
        const tween = self.tween orelse return self.resting;
        return tween.valueAt(now_ms);
    }

    /// True while the value is still on its way.
    pub fn moving(self: Glide, now_ms: i64) bool {
        const tween = self.tween orelse return false;
        return !tween.done(now_ms);
    }

    /// Drops a finished tween. Call once nothing on the surface moves.
    pub fn settle(self: *Glide) void {
        self.tween = null;
    }

    /// Sends the value from where it is now to `to`, taking `base_ms` (see
    /// `Animator.start`). `what` names the motion in the log.
    pub fn moveTo(self: *Glide, animator: *Animator, what: []const u8, to: f32, base_ms: u32, now_ms: i64) void {
        const from = self.at(now_ms);
        self.resting = to;
        self.tween = animator.start(what, from, to, base_ms, easing.standard, now_ms);
    }
};

const testing = std.testing;

test "with animation off the value jumps" {
    var animator = Animator{ .settings = .{}, .surface_name = "test" };
    var glide = Glide{};
    glide.moveTo(&animator, "x", 1, 100, 0);
    try testing.expectEqual(@as(f32, 1), glide.at(0));
    try testing.expect(!glide.moving(0));
}

test "with animation on the value glides from where it is" {
    var animator = Animator{ .settings = .{ .enabled = true }, .surface_name = "test" };
    var glide = Glide{};
    glide.moveTo(&animator, "x", 1, 100, 1000);
    try testing.expect(glide.moving(1050));
    try testing.expect(glide.at(1050) > 0 and glide.at(1050) < 1);
    try testing.expectEqual(@as(f32, 1), glide.at(1100));
    glide.settle();
    try testing.expect(!glide.moving(1100));
    try testing.expectEqual(@as(f32, 1), glide.at(1100));
}
