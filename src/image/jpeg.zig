// SPDX-License-Identifier: GPL-3.0-or-later
//! Decodes (and, for tests and tools, encodes) JPEG images with libjpeg
//! through the small C shim in `jpeg_shim.c`. This is the only file that
//! touches the shim; callers see plain Zig slices.

const std = @import("std");
const c = @import("jpeg_c");
const Image = @import("png.zig").Image;

const bytes_per_pixel = 4;
/// Quality of the pictures `encodeRgba` makes. Tests only need them valid.
const encode_quality = 90;

/// Decodes the JPEG in `bytes` to RGBA with alpha 255. Pictures of more than
/// `max_pixels` pixels are refused before any pixel memory is asked for. The
/// caller owns the result.
pub fn decodeMemory(allocator: std.mem.Allocator, bytes: []const u8, max_pixels: u64) !Image {
    var width: u32 = 0;
    var height: u32 = 0;
    if (c.ryoku_jpeg_read_size(bytes.ptr, bytes.len, &width, &height) != 0) return error.InvalidJpeg;
    if (width == 0 or height == 0) return error.InvalidJpeg;
    if (@as(u64, width) * height > max_pixels) return error.JpegTooLarge;

    const rgba = try allocator.alloc(u8, @as(usize, width) * height * bytes_per_pixel);
    errdefer allocator.free(rgba);
    if (c.ryoku_jpeg_decode_rgba(bytes.ptr, bytes.len, rgba.ptr, rgba.len) != 0) return error.InvalidJpeg;
    return .{ .width = width, .height = height, .rgba = rgba };
}

/// Compresses `rgba` (`width` * `height` straight RGBA pixels) to a JPEG.
/// The caller owns the result.
pub fn encodeRgba(allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32) ![]u8 {
    if (rgba.len != @as(usize, width) * height * bytes_per_pixel) return error.SizeMismatch;
    var buffer: [*c]u8 = null;
    var length: usize = 0;
    if (c.ryoku_jpeg_encode_rgba(rgba.ptr, width, height, encode_quality, &buffer, &length) != 0) return error.EncodeFailed;
    defer c.ryoku_jpeg_free(buffer);
    return allocator.dupe(u8, buffer[0..length]);
}

fn solidPixels(comptime count: usize, colour: [4]u8) [count * bytes_per_pixel]u8 {
    var pixels: [count * bytes_per_pixel]u8 = undefined;
    for (0..count) |index| @memcpy(pixels[index * bytes_per_pixel ..][0..bytes_per_pixel], &colour);
    return pixels;
}

test "a JPEG survives an encode and decode with its size and colour" {
    const pixels = solidPixels(64, .{ 255, 0, 0, 255 });
    const encoded = try encodeRgba(std.testing.allocator, &pixels, 8, 8);
    defer std.testing.allocator.free(encoded);

    var image = try decodeMemory(std.testing.allocator, encoded, 1000);
    defer image.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 8), image.width);
    try std.testing.expectEqual(@as(u32, 8), image.height);
    try std.testing.expect(image.rgba[0] > 240 and image.rgba[1] < 16 and image.rgba[2] < 16);
    try std.testing.expectEqual(@as(u8, 255), image.rgba[3]);
}

test "a too large or broken JPEG is refused" {
    const pixels = solidPixels(64, .{ 0, 0, 255, 255 });
    const encoded = try encodeRgba(std.testing.allocator, &pixels, 8, 8);
    defer std.testing.allocator.free(encoded);
    try std.testing.expectError(error.JpegTooLarge, decodeMemory(std.testing.allocator, encoded, 63));
    try std.testing.expectError(error.InvalidJpeg, decodeMemory(std.testing.allocator, "not a jpeg", 1000));
    try std.testing.expectError(error.InvalidJpeg, decodeMemory(std.testing.allocator, encoded[0 .. encoded.len / 2], 1000));
}
