// SPDX-License-Identifier: GPL-3.0-or-later
//! Decodes (and, for tests and tools, encodes) WebP images with libwebp.
//! This is the only file that touches libwebp; callers see plain Zig slices.

const std = @import("std");
const c = @import("webp_c");
const Image = @import("png.zig").Image;

const bytes_per_pixel = 4;

/// Decodes the WebP in `bytes` to straight RGBA. Pictures of more than
/// `max_pixels` pixels are refused before any pixel memory is asked for. The
/// caller owns the result.
pub fn decodeMemory(allocator: std.mem.Allocator, bytes: []const u8, max_pixels: u64) !Image {
    var width: c_int = 0;
    var height: c_int = 0;
    if (c.WebPGetInfo(bytes.ptr, bytes.len, &width, &height) == 0) return error.InvalidWebp;
    if (width <= 0 or height <= 0) return error.InvalidWebp;
    const pixel_width: u32 = @intCast(width);
    const pixel_height: u32 = @intCast(height);
    if (@as(u64, pixel_width) * pixel_height > max_pixels) return error.WebpTooLarge;

    const rgba = try allocator.alloc(u8, @as(usize, pixel_width) * pixel_height * bytes_per_pixel);
    errdefer allocator.free(rgba);
    const row_bytes: c_int = width * bytes_per_pixel;
    if (c.WebPDecodeRGBAInto(bytes.ptr, bytes.len, rgba.ptr, rgba.len, row_bytes) == null) return error.InvalidWebp;
    return .{ .width = pixel_width, .height = pixel_height, .rgba = rgba };
}

/// Compresses `rgba` (`width` * `height` straight RGBA pixels) to a lossless
/// WebP. The caller owns the result.
pub fn encodeLosslessRgba(allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32) ![]u8 {
    if (rgba.len != @as(usize, width) * height * bytes_per_pixel) return error.SizeMismatch;
    var buffer: [*c]u8 = null;
    const row_bytes: c_int = @intCast(width * bytes_per_pixel);
    const length = c.WebPEncodeLosslessRGBA(rgba.ptr, @intCast(width), @intCast(height), row_bytes, &buffer);
    if (length == 0) return error.EncodeFailed;
    defer c.WebPFree(buffer);
    return allocator.dupe(u8, buffer[0..length]);
}

test "a lossless WebP keeps its size and exact colours" {
    const pixels = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 255 };
    const encoded = try encodeLosslessRgba(std.testing.allocator, &pixels, 2, 1);
    defer std.testing.allocator.free(encoded);

    var image = try decodeMemory(std.testing.allocator, encoded, 100);
    defer image.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 2), image.width);
    try std.testing.expectEqual(@as(u32, 1), image.height);
    try std.testing.expectEqualSlices(u8, &pixels, image.rgba);
}

test "a too large or broken WebP is refused" {
    const pixels = [_]u8{ 0, 0, 255, 255 };
    const encoded = try encodeLosslessRgba(std.testing.allocator, &pixels, 1, 1);
    defer std.testing.allocator.free(encoded);
    try std.testing.expectError(error.WebpTooLarge, decodeMemory(std.testing.allocator, encoded, 0));
    try std.testing.expectError(error.InvalidWebp, decodeMemory(std.testing.allocator, "not a webp", 100));
}
