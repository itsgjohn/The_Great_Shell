// SPDX-License-Identifier: GPL-3.0-or-later
//! `png-probe`: prints a PNG's size and the colours of chosen pixels, for
//! the screenshot check, which has no image library in POSIX sh.
//!
//! Usage: png-probe <file> [<x> <y>]...
//! Prints `<width>x<height>` on the first line, then `r g b` for each
//! point, one per line (`outside` for a point off the picture).

const std = @import("std");
const images = @import("shell_images");

const usage_status = 2;
const failure_status = 1;
const usage_text = "Usage: png-probe <file> [<x> <y>]...\n";

/// Prints the size and the asked pixels of one PNG.
pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len < 2 or args.len % 2 != 0) {
        try std.Io.File.stderr().writeStreamingAll(init.io, usage_text);
        return usage_status;
    }
    var image = images.png.decodeFile(arena, args[1]) catch return failure_status;
    defer image.deinit(arena);

    var output: std.ArrayList(u8) = .empty;
    try output.print(arena, "{d}x{d}\n", .{ image.width, image.height });
    var index: usize = 2;
    while (index < args.len) : (index += 2) {
        const x = try std.fmt.parseInt(u32, args[index], 10);
        const y = try std.fmt.parseInt(u32, args[index + 1], 10);
        try appendPixel(arena, &output, image, x, y);
    }
    try std.Io.File.stdout().writeStreamingAll(init.io, output.items);
    return 0;
}

// Adds the pixel at `x`, `y` as "r g b", or "outside".
fn appendPixel(allocator: std.mem.Allocator, output: *std.ArrayList(u8), image: images.png.Image, x: u32, y: u32) !void {
    if (x >= image.width or y >= image.height) return output.appendSlice(allocator, "outside\n");
    const start = (@as(usize, y) * image.width + x) * images.png.bytes_per_pixel;
    const pixel = image.rgba[start..][0..3];
    try output.print(allocator, "{d} {d} {d}\n", .{ pixel[0], pixel[1], pixel[2] });
}

test "a pixel prints as r g b, and off the picture as outside" {
    var rgba = [_]u8{ 1, 2, 3, 255 };
    const image = images.png.Image{ .width = 1, .height = 1, .rgba = &rgba };
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(std.testing.allocator);
    try appendPixel(std.testing.allocator, &output, image, 0, 0);
    try appendPixel(std.testing.allocator, &output, image, 1, 0);
    try std.testing.expectEqualStrings("1 2 3\noutside\n", output.items);
}
