// SPDX-License-Identifier: GPL-3.0-or-later
//! The highlight of the one hovered item (a bar module, a list row, a
//! button): it fades in on the item under the pointer and out when the
//! pointer leaves. Moving to another item starts that one from nothing, so
//! only one item is ever lit.

const std = @import("std");
const Animator = @import("animator.zig").Animator;
const Glide = @import("glide.zig").Glide;
const durations = @import("durations.zig");

/// Fully lit.
const lit: f32 = 1;
/// Not lit.
const dark: f32 = 0;

/// Which item is lit and how much.
pub const HoverFade = struct {
    /// The lit item, or the one that was lit and has faded out.
    item: ?u8 = null,
    amount: Glide = .{},

    /// Follows the pointer: `target` is the item under it, or null. Returns
    /// whether the surface must be drawn again.
    pub fn pointAt(self: *HoverFade, animator: *Animator, what: []const u8, target: ?u8, now_ms: i64) bool {
        const wanted = target orelse return self.fadeOut(animator, what, now_ms);
        if (self.item == wanted and self.amount.resting == lit) return false;
        // The item lit before snaps off; only the new one fades in.
        if (self.item != wanted) self.amount = .{};
        self.item = wanted;
        self.amount.moveTo(animator, what, lit, durations.hover_ms, now_ms);
        return true;
    }

    /// How lit the item at `index` is at `now_ms`, from 0 to 1.
    pub fn of(self: HoverFade, index: usize, now_ms: i64) f32 {
        const lit_item = self.item orelse return dark;
        if (lit_item != index) return dark;
        return self.amount.at(now_ms);
    }

    /// True while a fade runs.
    pub fn moving(self: HoverFade, now_ms: i64) bool {
        return self.amount.moving(now_ms);
    }

    /// Drops a finished fade.
    pub fn settle(self: *HoverFade) void {
        self.amount.settle();
    }

    fn fadeOut(self: *HoverFade, animator: *Animator, what: []const u8, now_ms: i64) bool {
        if (self.item == null or self.amount.resting == dark) return false;
        self.amount.moveTo(animator, what, dark, durations.hover_ms, now_ms);
        return true;
    }
};

const testing = std.testing;

test "without animation the highlight is on or off at once" {
    var animator = Animator{ .settings = .{}, .surface_name = "test" };
    var fade = HoverFade{};
    try testing.expect(fade.pointAt(&animator, "h", 2, 0));
    try testing.expectEqual(@as(f32, 1), fade.of(2, 0));
    try testing.expectEqual(@as(f32, 0), fade.of(1, 0));
    try testing.expect(!fade.pointAt(&animator, "h", 2, 1));
    try testing.expect(fade.pointAt(&animator, "h", null, 2));
    try testing.expectEqual(@as(f32, 0), fade.of(2, 2));
    try testing.expect(!fade.pointAt(&animator, "h", null, 3));
}

test "with animation the highlight fades in and out" {
    var animator = Animator{ .settings = .{ .enabled = true }, .surface_name = "test" };
    var fade = HoverFade{};
    try testing.expect(fade.pointAt(&animator, "h", 0, 1000));
    try testing.expect(fade.moving(1000 + durations.hover_ms / 2));
    const half = fade.of(0, 1000 + durations.hover_ms / 2);
    try testing.expect(half > 0 and half < 1);
    try testing.expectEqual(@as(f32, 1), fade.of(0, 1000 + durations.hover_ms));
    try testing.expect(fade.pointAt(&animator, "h", null, 2000));
    try testing.expectEqual(@as(f32, 0), fade.of(0, 2000 + durations.hover_ms));
}

test "moving to another item starts it from nothing" {
    var animator = Animator{ .settings = .{ .enabled = true }, .surface_name = "test" };
    var fade = HoverFade{};
    _ = fade.pointAt(&animator, "h", 0, 0);
    try testing.expect(fade.pointAt(&animator, "h", 1, durations.hover_ms));
    try testing.expectEqual(@as(f32, 0), fade.of(0, durations.hover_ms));
    try testing.expectEqual(@as(f32, 0), fade.of(1, durations.hover_ms));
}
