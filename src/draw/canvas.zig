// SPDX-License-Identifier: GPL-3.0-or-later
//! A canvas to draw into: XRGB8888 pixels in memory that someone else owns.

const std = @import("std");
const Rgb = @import("../theme.zig").Rgb;

/// Size of one XRGB8888 pixel.
pub const bytes_per_pixel = 4;
/// Size of one RGBA pixel in a picture handed to `blendImage`.
pub const rgba_bytes_per_pixel = 4;

/// A view of `width` * `height` pixels, stored row by row without padding.
/// The caller owns the memory and keeps it alive while the canvas is used.
pub const Canvas = struct {
    pixels: []u32,
    width: u32,
    height: u32,

    /// Paints every pixel in `colour`.
    pub fn fill(self: Canvas, colour: Rgb) void {
        @memset(self.pixels, colour.toXrgb());
    }

    /// Mixes `colour` into the pixel at `x`, `y`: `coverage` 0 leaves it as it
    /// is, 255 replaces it. Positions outside the canvas are ignored, so shapes
    /// may hang over an edge.
    pub fn blendPixel(self: Canvas, x: i32, y: i32, colour: Rgb, coverage: u8) void {
        if (x < 0 or y < 0) return;
        const column: u32 = @intCast(x);
        const row: u32 = @intCast(y);
        if (column >= self.width or row >= self.height) return;

        const pixel = &self.pixels[@as(usize, row) * self.width + column];
        pixel.* = Rgb.fromXrgb(pixel.*).mix(colour, coverage).toXrgb();
    }

    /// Draws a straight-alpha RGBA picture (`width` * `height` pixels, four
    /// bytes each, row by row) with its top left corner at `x`, `y`. Parts
    /// outside the canvas are skipped.
    pub fn blendImage(self: Canvas, x: i32, y: i32, rgba: []const u8, width: u32, height: u32) void {
        std.debug.assert(rgba.len == @as(usize, width) * height * rgba_bytes_per_pixel);
        for (0..height) |row| {
            for (0..width) |column| {
                const start = (row * width + column) * rgba_bytes_per_pixel;
                const colour: Rgb = .{ .red = rgba[start], .green = rgba[start + 1], .blue = rgba[start + 2] };
                const target_x = x + @as(i32, @intCast(column));
                const target_y = y + @as(i32, @intCast(row));
                self.blendPixel(target_x, target_y, colour, rgba[start + 3]);
            }
        }
    }

    /// Paints `length` pixels of row `y` in `colour`, starting at column `x`.
    /// The part that falls outside the canvas is skipped, so a span may hang
    /// over an edge. This is much quicker than blending pixel by pixel.
    pub fn fillSpan(self: Canvas, x: i32, y: i32, length: u32, colour: Rgb) void {
        if (y < 0 or y >= self.height) return;
        // 64-bit so that `x + length` cannot overflow.
        const first = @max(@as(i64, x), 0);
        const end = @min(@as(i64, x) + length, self.width);
        if (first >= end) return;

        const row_start = @as(usize, @intCast(y)) * self.width;
        const span = self.pixels[row_start + @as(usize, @intCast(first)) ..][0..@as(usize, @intCast(end - first))];
        @memset(span, colour.toXrgb());
    }
};

/// Returns the number of bytes in one row of a canvas `width` pixels wide.
/// `width` must already have passed `bufferSize`, which rules out overflow.
pub fn stride(width: u32) u32 {
    return width * bytes_per_pixel;
}

/// Returns the number of bytes needed for a canvas of the given size.
pub fn bufferSize(width: u32, height: u32) !usize {
    if (width == 0 or height == 0) return error.EmptyCanvas;

    const row_bytes = try std.math.mul(u32, width, bytes_per_pixel);
    return std.math.mul(usize, row_bytes, height);
}

test "a bar sized buffer holds four bytes per pixel" {
    try std.testing.expectEqual(@as(usize, 184320), try bufferSize(1280, 36));
}

test "a stride is one row of pixels in bytes" {
    try std.testing.expectEqual(@as(u32, 5120), stride(1280));
}

test "a canvas without pixels is refused" {
    try std.testing.expectError(error.EmptyCanvas, bufferSize(0, 36));
    try std.testing.expectError(error.EmptyCanvas, bufferSize(1280, 0));
}

test "a size that does not fit is refused" {
    // The first width whose row no longer fits in the 32-bit stride.
    const too_wide = std.math.maxInt(u32) / bytes_per_pixel + 1;
    try std.testing.expectError(error.Overflow, bufferSize(too_wide, 1));
}

test "fill paints every pixel" {
    var pixels: [6]u32 = @splat(0);
    const canvas: Canvas = .{ .pixels = &pixels, .width = 3, .height = 2 };

    canvas.fill(.{ .red = 0x17, .green = 0x16, .blue = 0x1d });

    for (pixels) |pixel| {
        try std.testing.expectEqual(@as(u32, 0x0017161d), pixel);
    }
}

const black: Rgb = .{ .red = 0, .green = 0, .blue = 0 };
const white: Rgb = .{ .red = 0xff, .green = 0xff, .blue = 0xff };

// Blends `colour` over a single pixel of colour `old` and returns the result.
fn blendOnePixel(old: Rgb, colour: Rgb, coverage: u8) u32 {
    var pixels = [_]u32{old.toXrgb()};
    const canvas: Canvas = .{ .pixels = &pixels, .width = 1, .height = 1 };
    canvas.blendPixel(0, 0, colour, coverage);
    return pixels[0];
}

test "full coverage replaces the pixel" {
    try std.testing.expectEqual(@as(u32, 0x00ffffff), blendOnePixel(black, white, 255));
    try std.testing.expectEqual(@as(u32, 0x00000000), blendOnePixel(white, black, 255));
}

test "zero coverage leaves the pixel unchanged" {
    try std.testing.expectEqual(@as(u32, 0x00000000), blendOnePixel(black, white, 0));
}

test "half coverage lands between the two colours" {
    try std.testing.expectEqual(@as(u32, 0x007f7f7f), blendOnePixel(black, white, 127));
    try std.testing.expectEqual(@as(u32, 0x00808080), blendOnePixel(white, black, 127));
}

test "blending changes only the addressed pixel" {
    var pixels: [6]u32 = @splat(0);
    const canvas: Canvas = .{ .pixels = &pixels, .width = 3, .height = 2 };

    canvas.blendPixel(2, 1, white, 255);

    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 0, 0, 0, 0x00ffffff }, &pixels);
}

test "blending outside the canvas changes nothing" {
    var pixels: [6]u32 = @splat(0);
    const canvas: Canvas = .{ .pixels = &pixels, .width = 3, .height = 2 };

    canvas.blendPixel(-1, 0, white, 255);
    canvas.blendPixel(0, -1, white, 255);
    canvas.blendPixel(3, 0, white, 255);
    canvas.blendPixel(0, 2, white, 255);
    canvas.blendPixel(std.math.minInt(i32), std.math.maxInt(i32), white, 255);

    try std.testing.expectEqualSlices(u32, &@as([6]u32, @splat(0)), &pixels);
}

test "a span is clipped to the canvas on both sides" {
    var pixels: [6]u32 = @splat(0);
    const canvas: Canvas = .{ .pixels = &pixels, .width = 3, .height = 2 };

    canvas.fillSpan(-2, 0, 4, white);
    canvas.fillSpan(2, 1, 100, white);
    canvas.fillSpan(0, 2, 3, white);
    canvas.fillSpan(0, -1, 3, white);
    canvas.fillSpan(5, 0, 3, white);

    const on: u32 = 0x00ffffff;
    try std.testing.expectEqualSlices(u32, &.{ on, on, 0, 0, 0, on }, &pixels);
}

test "an image blends by its alpha and is clipped" {
    var pixels: [4]u32 = @splat(0);
    const canvas: Canvas = .{ .pixels = &pixels, .width = 2, .height = 2 };
    // Opaque white, transparent white, and half white on black.
    const image = [_]u8{ 255, 255, 255, 255, 255, 255, 255, 0, 255, 255, 255, 127, 255, 255, 255, 255 };

    canvas.blendImage(0, 0, &image, 2, 2);
    try std.testing.expectEqualSlices(u32, &.{ 0x00ffffff, 0, 0x007f7f7f, 0x00ffffff }, &pixels);

    // Moved so only the first image pixel lands on the canvas.
    pixels = @splat(0);
    canvas.blendImage(1, 1, &image, 2, 2);
    try std.testing.expectEqualSlices(u32, &.{ 0, 0, 0, 0x00ffffff }, &pixels);
}
