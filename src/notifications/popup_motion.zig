// SPDX-License-Identifier: GPL-3.0-or-later
//! How a new notification card looks part of the way through appearing: it
//! slides in from the screen edge of its corner and fades in. Applied to a
//! finished card (premultiplied ARGB with its corners cut), so fading is
//! scaling every channel, alpha included.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;

/// The screen edge a card slides in from.
pub const Edge = enum { left, right };

/// How far a card starts from its place, in pixels.
pub const slide_distance = 48;
/// A see-through pixel.
const clear_pixel: u32 = 0;
const channel_mask: u32 = 0xff;
const bits_per_channel = 8;
const channel_count = 4;

/// Moves and fades the card on `canvas` to how it looks at `progress`, from
/// 0 (just appearing) to 1 (in place). Does nothing at 1.
pub fn apply(canvas: Canvas, progress: f32, edge: Edge) void {
    if (progress >= 1) return;
    const clamped = std.math.clamp(progress, 0, 1);
    const offset: u32 = @intFromFloat(@round((1 - clamped) * slide_distance));
    for (0..canvas.height) |row| {
        const pixels = canvas.pixels[row * canvas.width ..][0..canvas.width];
        shiftRow(pixels, @min(offset, canvas.width), edge);
    }
    fade(canvas.pixels, clamped);
}

// Moves a row `offset` pixels towards `edge`, clearing what it leaves.
fn shiftRow(pixels: []u32, offset: u32, edge: Edge) void {
    if (offset == 0) return;
    const kept = pixels.len - offset;
    switch (edge) {
        .right => {
            std.mem.copyBackwards(u32, pixels[offset..], pixels[0..kept]);
            @memset(pixels[0..offset], clear_pixel);
        },
        .left => {
            std.mem.copyForwards(u32, pixels[0..kept], pixels[offset..]);
            @memset(pixels[kept..], clear_pixel);
        },
    }
}

/// Scales every channel by `amount`, as premultiplied alpha needs.
pub fn fade(pixels: []u32, amount: f32) void {
    const scale: u32 = @intFromFloat(@round(amount * channel_mask));
    for (pixels) |*pixel| {
        var faded: u32 = 0;
        for (0..channel_count) |channel| {
            const shift: u5 = @intCast(channel * bits_per_channel);
            const value = (pixel.* >> shift) & channel_mask;
            faded |= (value * scale / channel_mask) << shift;
        }
        pixel.* = faded;
    }
}

const testing = std.testing;
const opaque_white: u32 = 0xffffffff;

test "a card in place is left alone" {
    var pixels: [4]u32 = @splat(opaque_white);
    apply(.{ .pixels = &pixels, .width = 2, .height = 2 }, 1, .right);
    for (pixels) |pixel| try testing.expectEqual(opaque_white, pixel);
}

test "an appearing card starts see-through" {
    var pixels: [4]u32 = @splat(opaque_white);
    apply(.{ .pixels = &pixels, .width = 2, .height = 2 }, 0, .right);
    for (pixels) |pixel| try testing.expectEqual(clear_pixel, pixel);
}

test "half way the card is shifted towards its edge and half faded" {
    const width = slide_distance * 2;
    var pixels: [width]u32 = @splat(clear_pixel);
    pixels[0] = opaque_white;
    apply(.{ .pixels = &pixels, .width = width, .height = 1 }, 0.5, .right);
    try testing.expectEqual(clear_pixel, pixels[0]);
    const moved = pixels[slide_distance / 2];
    try testing.expect(moved != clear_pixel and moved != opaque_white);
}

test "a card in a left corner slides from the left" {
    const width = slide_distance * 2;
    var pixels: [width]u32 = @splat(clear_pixel);
    pixels[width - 1] = opaque_white;
    apply(.{ .pixels = &pixels, .width = width, .height = 1 }, 0.5, .left);
    try testing.expectEqual(clear_pixel, pixels[width - 1]);
    try testing.expect(pixels[width - 1 - slide_distance / 2] != clear_pixel);
}
