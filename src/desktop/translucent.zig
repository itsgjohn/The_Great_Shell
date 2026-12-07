// SPDX-License-Identifier: GPL-3.0-or-later
//! Paints anything that draws with opaque colours into a see-through
//! (premultiplied ARGB) buffer. The drawing code only knows how to blend
//! onto an opaque background, so it is run twice, over black and over
//! white. A pixel's colour over black is `colour * alpha`, which is exactly
//! the premultiplied value; over white it is that plus `255 * (1 - alpha)`,
//! so the difference between the two tells the alpha.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;

const alpha_shift = 24;
const channel_mask = 0xff;
const full_alpha = 255;
const black: u32 = 0x000000;
const white: u32 = 0xffffff;

/// Fills `canvas` with what `painter.paint(canvas)` draws, with alpha.
/// `allocator` holds one scratch canvas of the same size during the call and
/// the call frees it. The painter must draw the same thing both times.
pub fn render(allocator: std.mem.Allocator, canvas: Canvas, painter: anytype) !void {
    const scratch_pixels = try allocator.alloc(u32, canvas.pixels.len);
    defer allocator.free(scratch_pixels);
    const scratch = Canvas{ .pixels = scratch_pixels, .width = canvas.width, .height = canvas.height };

    @memset(canvas.pixels, black);
    try painter.paint(canvas);
    @memset(scratch.pixels, white);
    try painter.paint(scratch);

    for (canvas.pixels, scratch.pixels) |*over_black, over_white| {
        over_black.* = withAlpha(over_black.*, over_white);
    }
}

// The pixel over black, given the alpha that the pixel over white implies.
fn withAlpha(over_black: u32, over_white: u32) u32 {
    var most_lost: u32 = 0;
    var shift: u5 = 0;
    while (shift < alpha_shift) : (shift += 8) {
        const lost = channel(over_white, shift) -| channel(over_black, shift);
        most_lost = @max(most_lost, lost);
    }
    const alpha = full_alpha - most_lost;
    var result: u32 = alpha << alpha_shift;
    shift = 0;
    while (shift < alpha_shift) : (shift += 8) {
        // A premultiplied colour may not exceed its alpha.
        result |= @min(channel(over_black, shift), alpha) << shift;
    }
    return result;
}

fn channel(pixel: u32, shift: u5) u32 {
    return (pixel >> shift) & channel_mask;
}

const Probe = struct {
    pub fn paint(_: Probe, canvas: Canvas) !void {
        const half: u8 = 128;
        canvas.fillSpan(0, 0, 1, .{ .red = 255, .green = 0, .blue = 0 });
        canvas.blendPixel(1, 0, .{ .red = 255, .green = 255, .blue = 255 }, half);
    }
};

test "untouched pixels are see-through, solid ones opaque, soft ones in between" {
    var pixels: [3]u32 = undefined;
    const canvas = Canvas{ .pixels = &pixels, .width = 3, .height = 1 };
    try render(std.testing.allocator, canvas, Probe{});
    try std.testing.expectEqual(@as(u32, 0xffff0000), pixels[0]);
    const soft = pixels[1];
    try std.testing.expectEqual(@as(u32, 0x80), soft >> alpha_shift);
    try std.testing.expect((soft & channel_mask) <= soft >> alpha_shift);
    try std.testing.expectEqual(@as(u32, 0), pixels[2]);
}
