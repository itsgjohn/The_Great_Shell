// SPDX-License-Identifier: GPL-3.0-or-later
//! Encodes XRGB8888 pixels (the shell's own pixel format) as an opaque RGB
//! PNG with libpng's simplified API. Callers see plain Zig slices.

const std = @import("std");
const c = @import("png_c");
const png = @import("png.zig");

/// Bytes per pixel handed to libpng: red, green, blue.
const rgb_bytes_per_pixel = 3;

/// Encodes `width` x `height` XRGB8888 pixels (top byte ignored) as a PNG
/// in memory. The caller owns the result.
pub fn encodeXrgb(allocator: std.mem.Allocator, pixels: []const u32, width: u32, height: u32) ![]u8 {
    if (width == 0 or height == 0) return error.EmptyImage;
    if (pixels.len != @as(usize, width) * height) return error.SizeMismatch;
    const rgb = try toRgb(allocator, pixels);
    defer allocator.free(rgb);

    var header = std.mem.zeroes(c.png_image);
    header.version = c.PNG_IMAGE_VERSION;
    header.width = width;
    header.height = height;
    header.format = c.PNG_FORMAT_RGB;
    defer c.png_image_free(&header);

    // The first call only measures; the second writes into memory of that size.
    var size: c.png_alloc_size_t = 0;
    if (c.png_image_write_to_memory(&header, null, &size, 0, rgb.ptr, 0, null) == 0) return error.PngEncodeFailed;
    const encoded = try allocator.alloc(u8, size);
    errdefer allocator.free(encoded);
    if (c.png_image_write_to_memory(&header, encoded.ptr, &size, 0, rgb.ptr, 0, null) == 0) return error.PngEncodeFailed;
    // The measured size is an upper bound; the written one can be smaller.
    return allocator.realloc(encoded, size);
}

// Unpacks XRGB words into red, green, blue bytes.
fn toRgb(allocator: std.mem.Allocator, pixels: []const u32) ![]u8 {
    const rgb = try allocator.alloc(u8, pixels.len * rgb_bytes_per_pixel);
    for (pixels, 0..) |pixel, index| {
        const start = index * rgb_bytes_per_pixel;
        rgb[start] = @truncate(pixel >> 16);
        rgb[start + 1] = @truncate(pixel >> 8);
        rgb[start + 2] = @truncate(pixel);
    }
    return rgb;
}

test "pixels survive an encode and decode round trip" {
    const allocator = std.testing.allocator;
    const pixels = [_]u32{ 0xff0000, 0x00ff00, 0x0000ff, 0xab_123456, 0xffffff, 0x000000 };
    const encoded = try encodeXrgb(allocator, &pixels, 3, 2);
    defer allocator.free(encoded);
    try std.testing.expectEqualSlices(u8, "\x89PNG", encoded[0..4]);

    var image = try png.decodeMemory(allocator, encoded);
    defer image.deinit(allocator);
    try std.testing.expectEqual(@as(u32, 3), image.width);
    try std.testing.expectEqual(@as(u32, 2), image.height);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, image.rgba[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, image.rgba[8..12]);
    // The ignored top byte does not leak into the picture.
    try std.testing.expectEqualSlices(u8, &.{ 0x12, 0x34, 0x56, 255 }, image.rgba[12..16]);
}

test "an empty or mismatched picture is refused" {
    const pixels = [_]u32{0};
    try std.testing.expectError(error.EmptyImage, encodeXrgb(std.testing.allocator, &pixels, 0, 1));
    try std.testing.expectError(error.SizeMismatch, encodeXrgb(std.testing.allocator, &pixels, 2, 1));
}
