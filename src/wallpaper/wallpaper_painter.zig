// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws a decoded picture onto a wallpaper canvas in a fill mode: the
//! `surface` colour first, then the picture placed by `fill_placement.zig`.
//! The scaled copy is made once, drawn and freed, so only the output-sized
//! buffer stays in memory.

const std = @import("std");
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const scale = @import("../image/scale.zig");
const Image = @import("../image/decode.zig").Image;
const fill_placement = @import("fill_placement.zig");

/// Paints the whole of `canvas`: `background` where the picture does not
/// reach, the picture elsewhere. `allocator` only holds the scaled copy
/// while this runs.
pub fn paint(allocator: std.mem.Allocator, canvas: Canvas, background: theme.Rgb, image: *const Image, mode: schema.WallpaperFill) !void {
    canvas.fill(background);
    const placement = fill_placement.place(mode, image.width, image.height, canvas.width, canvas.height);
    if (placement.tiled) return paintTiles(canvas, image);
    if (placement.width == image.width and placement.height == image.height) {
        return canvas.blendImage(placement.x, placement.y, image.rgba, image.width, image.height);
    }
    const scaled = try scale.scaleToSize(allocator, image.rgba, image.width, image.height, placement.width, placement.height);
    defer allocator.free(scaled);
    canvas.blendImage(placement.x, placement.y, scaled, placement.width, placement.height);
}

// Repeats the picture across the canvas from the top left corner.
fn paintTiles(canvas: Canvas, image: *const Image) void {
    var y: u32 = 0;
    while (y < canvas.height) : (y += image.height) {
        var x: u32 = 0;
        while (x < canvas.width) : (x += image.width) {
            canvas.blendImage(@intCast(x), @intCast(y), image.rgba, image.width, image.height);
        }
    }
}

const red = theme.Rgb{ .red = 255, .green = 0, .blue = 0 };
const blue = theme.Rgb{ .red = 0, .green = 0, .blue = 255 };
const grey = theme.Rgb{ .red = 40, .green = 40, .blue = 40 };

// A 2x1 picture: one red pixel, then one blue pixel.
const test_pixels = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 255 };

fn pixelAt(canvas: Canvas, x: u32, y: u32) u32 {
    return canvas.pixels[@as(usize, y) * canvas.width + x];
}

fn expectRow(canvas: Canvas, y: u32, expected: []const theme.Rgb) !void {
    for (expected, 0..) |colour, x| {
        try std.testing.expectEqual(colour.toXrgb(), pixelAt(canvas, @intCast(x), y));
    }
}

test "stretch puts red on the left half and blue on the right" {
    var pixels: [4 * 2]u32 = undefined;
    const canvas = Canvas{ .pixels = &pixels, .width = 4, .height = 2 };
    const image = Image{ .width = 2, .height = 1, .rgba = @constCast(&test_pixels) };
    try paint(std.testing.allocator, canvas, grey, &image, .stretch);
    try expectRow(canvas, 0, &.{ red, red, blue, blue });
    try expectRow(canvas, 1, &.{ red, red, blue, blue });
}

test "contain leaves the background above and below" {
    var pixels: [2 * 4]u32 = undefined;
    const canvas = Canvas{ .pixels = &pixels, .width = 2, .height = 4 };
    const image = Image{ .width = 2, .height = 1, .rgba = @constCast(&test_pixels) };
    try paint(std.testing.allocator, canvas, grey, &image, .contain);
    try expectRow(canvas, 0, &.{ grey, grey });
    try expectRow(canvas, 1, &.{ red, blue });
    try expectRow(canvas, 3, &.{ grey, grey });
}

test "cover fills every pixel and cuts the sides" {
    var pixels: [2 * 2]u32 = undefined;
    const canvas = Canvas{ .pixels = &pixels, .width = 2, .height = 2 };
    const image = Image{ .width = 2, .height = 1, .rgba = @constCast(&test_pixels) };
    try paint(std.testing.allocator, canvas, grey, &image, .cover);
    // Scaled to 4x2 and cut to the middle two columns: the red/blue boundary.
    try expectRow(canvas, 0, &.{ red, blue });
    try expectRow(canvas, 1, &.{ red, blue });
}

test "center draws the picture at its own size" {
    var pixels: [4 * 3]u32 = undefined;
    const canvas = Canvas{ .pixels = &pixels, .width = 4, .height = 3 };
    const image = Image{ .width = 2, .height = 1, .rgba = @constCast(&test_pixels) };
    try paint(std.testing.allocator, canvas, grey, &image, .center);
    try expectRow(canvas, 0, &.{ grey, grey, grey, grey });
    try expectRow(canvas, 1, &.{ grey, red, blue, grey });
}

test "tile repeats the picture across the output" {
    var pixels: [5 * 2]u32 = undefined;
    const canvas = Canvas{ .pixels = &pixels, .width = 5, .height = 2 };
    const image = Image{ .width = 2, .height = 1, .rgba = @constCast(&test_pixels) };
    try paint(std.testing.allocator, canvas, grey, &image, .tile);
    try expectRow(canvas, 0, &.{ red, blue, red, blue, red });
    try expectRow(canvas, 1, &.{ red, blue, red, blue, red });
}

test "a see-through picture shows the background" {
    var pixels: [1]u32 = undefined;
    const canvas = Canvas{ .pixels = &pixels, .width = 1, .height = 1 };
    var clear = [_]u8{ 255, 0, 0, 0 };
    const image = Image{ .width = 1, .height = 1, .rgba = &clear };
    try paint(std.testing.allocator, canvas, grey, &image, .stretch);
    try expectRow(canvas, 0, &.{grey});
}
