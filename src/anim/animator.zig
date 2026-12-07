// SPDX-License-Identifier: GPL-3.0-or-later
//! The animations of one surface: starts tweens with the config's duration_scale,
//! knows whether something on the surface is still moving, and so whether
//! the surface should ask the compositor for another frame. With animation
//! off it starts nothing, and callers show end states at once.
//!
//! Logs `anim: start <what>` per tween and `anim: idle <surface> after <n>
//! ms` when the last one ends; never a line per frame.

const std = @import("std");
const schema = @import("../config/schema.zig");
const easing = @import("easing.zig");
const Tween = @import("tween.zig").Tween;

/// The animations of one surface.
pub const Animator = struct {
    settings: schema.Animation,
    /// Names the surface in the idle log line.
    surface_name: []const u8,
    /// When the surface last went from still to moving; null while still.
    moving_since_ms: ?i64 = null,
    /// Frames drawn while something moved, for the exit log line.
    frames: u32 = 0,

    /// Starts a tween named `what` (for the log) from `from` to `to`, taking
    /// `base_ms` scaled by the config's duration_scale. Returns null when animation
    /// is off: the caller then shows `to` at once.
    pub fn start(
        self: *Animator,
        what: []const u8,
        from: f32,
        to: f32,
        base_ms: u32,
        curve: easing.Curve,
        now_ms: i64,
    ) ?Tween {
        if (!self.settings.enabled) return null;
        std.log.info("anim: start {s}", .{what});
        if (self.moving_since_ms == null) self.moving_since_ms = now_ms;
        return .{
            .from = from,
            .to = to,
            .start_ms = now_ms,
            .duration_ms = scaledDuration(base_ms, self.settings.duration_scale),
            .curve = curve,
        };
    }

    /// Call after drawing a frame, with whether any tween of the surface
    /// still runs at `now_ms`. True means: ask the compositor for a frame
    /// callback before presenting, and draw again when it comes.
    pub fn frameDrawn(self: *Animator, still_moving: bool, now_ms: i64) bool {
        if (still_moving) {
            self.frames += 1;
            return true;
        }
        const since = self.moving_since_ms orelse return false;
        self.moving_since_ms = null;
        std.log.info("anim: idle {s} after {d} ms", .{ self.surface_name, now_ms - since });
        return false;
    }
};

// `duration_scale` multiplies the duration, so 2 makes an animation twice as long.
fn scaledDuration(base_ms: u32, duration_scale: f32) u32 {
    const scaled = @as(f32, @floatFromInt(base_ms)) * duration_scale;
    return @intFromFloat(@round(scaled));
}

const testing = std.testing;

test "with animation off nothing starts" {
    var animator = Animator{ .settings = .{}, .surface_name = "test" };
    try testing.expect(animator.start("x", 0, 1, 100, easing.linear, 0) == null);
    try testing.expect(!animator.frameDrawn(false, 0));
    try testing.expectEqual(@as(u32, 0), animator.frames);
}

test "a running tween asks for frames until it ends" {
    var animator = Animator{ .settings = .{ .enabled = true }, .surface_name = "test" };
    const tween = animator.start("x", 0, 1, 100, easing.linear, 1000).?;
    try testing.expect(animator.frameDrawn(!tween.done(1050), 1050));
    try testing.expect(!animator.frameDrawn(!tween.done(1100), 1100));
    try testing.expect(animator.moving_since_ms == null);
    try testing.expectEqual(@as(u32, 1), animator.frames);
}

test "duration_scale scales the duration" {
    var animator = Animator{ .settings = .{ .enabled = true, .duration_scale = 4 }, .surface_name = "test" };
    const tween = animator.start("x", 0, 1, 180, easing.linear, 0).?;
    try testing.expectEqual(@as(u32, 720), tween.duration_ms);
    try testing.expectEqual(@as(u32, 45), scaledDuration(180, 0.25));
}
