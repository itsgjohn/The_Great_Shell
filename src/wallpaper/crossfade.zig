// SPDX-License-Identifier: GPL-3.0-or-later
//! A crossfade between two wallpaper pictures of the same size: the old
//! pixels, the new pixels and a tween from 0 to 1. The two pixel copies exist
//! only while the fade runs; `deinit` frees them.

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const Tween = @import("../anim/tween.zig").Tween;

/// A running fade. The pixel arrays belong to it.
pub const Crossfade = struct {
    from: []u32,
    to: []u32,
    tween: Tween,

    /// Frees both pixel copies.
    pub fn deinit(self: *Crossfade, allocator: std.mem.Allocator) void {
        allocator.free(self.from);
        allocator.free(self.to);
    }

    /// True once the new picture is fully shown.
    pub fn done(self: *const Crossfade, now_ms: i64) bool {
        return self.tween.done(now_ms);
    }

    /// Draws the mix at `now_ms` over the whole of `canvas`, which must have
    /// as many pixels as the fade's pictures.
    pub fn blendInto(self: *const Crossfade, canvas: Canvas, now_ms: i64) void {
        std.debug.assert(canvas.pixels.len == self.from.len);
        const fraction = self.tween.valueAt(now_ms);
        for (canvas.pixels, self.from, self.to) |*pixel, before, after| {
            pixel.* = theme.Rgb.fromXrgb(before).mixFraction(theme.Rgb.fromXrgb(after), fraction).toXrgb();
        }
    }
};

test "the fade starts on the old pixels and ends on the new ones" {
    const allocator = std.testing.allocator;
    const from = try allocator.dupe(u32, &.{ 0x00ff0000, 0x00ff0000 });
    const to = try allocator.dupe(u32, &.{ 0x000000ff, 0x000000ff });
    var fade = Crossfade{
        .from = from,
        .to = to,
        .tween = .{ .from = 0, .to = 1, .start_ms = 0, .duration_ms = 100, .curve = @import("../anim/easing.zig").linear },
    };
    defer fade.deinit(allocator);
    var pixels: [2]u32 = undefined;
    const canvas = Canvas{ .pixels = &pixels, .width = 2, .height = 1 };
    fade.blendInto(canvas, 0);
    try std.testing.expectEqual(@as(u32, 0x00ff0000), pixels[0]);
    fade.blendInto(canvas, 100);
    try std.testing.expectEqual(@as(u32, 0x000000ff), pixels[1]);
    try std.testing.expect(fade.done(100));
    try std.testing.expect(!fade.done(50));
}

test "halfway is an even mix" {
    const allocator = std.testing.allocator;
    var fade = Crossfade{
        .from = try allocator.dupe(u32, &.{0x00000000}),
        .to = try allocator.dupe(u32, &.{0x00fefefe}),
        .tween = .{ .from = 0, .to = 1, .start_ms = 0, .duration_ms = 100, .curve = @import("../anim/easing.zig").linear },
    };
    defer fade.deinit(allocator);
    var pixels: [1]u32 = undefined;
    fade.blendInto(.{ .pixels = &pixels, .width = 1, .height = 1 }, 50);
    const middle = theme.Rgb.fromXrgb(pixels[0]);
    try std.testing.expect(middle.red >= 126 and middle.red <= 128);
}
