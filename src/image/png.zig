// SPDX-License-Identifier: GPL-3.0-or-later
//! Decodes PNG images into 8-bit RGBA with libpng. This is the only file that
//! touches libpng; callers see plain Zig slices.

const std = @import("std");
const c = @import("png_c");

/// Bytes per pixel of the decoded RGBA data.
pub const bytes_per_pixel = 4;
/// Widest or tallest PNG accepted. Icons are small; this stops a corrupt or
/// hostile file from asking for a huge buffer.
pub const max_side = 2048;

/// A decoded picture: straight (not premultiplied) RGBA, row by row.
pub const Image = struct {
    width: u32,
    height: u32,
    rgba: []u8,

    /// Frees the pixels with the allocator that decoded them.
    pub fn deinit(self: *Image, allocator: std.mem.Allocator) void {
        allocator.free(self.rgba);
        self.* = undefined;
    }
};

/// Decodes the PNG file at `path`. The caller owns the result.
pub fn decodeFile(allocator: std.mem.Allocator, path: [:0]const u8) !Image {
    var header = emptyHeader();
    if (c.png_image_begin_read_from_file(&header, path.ptr) == 0) return error.InvalidPng;
    defer c.png_image_free(&header);
    return finishRead(allocator, &header, null);
}

/// Decodes a PNG held in memory. The caller owns the result.
pub fn decodeMemory(allocator: std.mem.Allocator, bytes: []const u8) !Image {
    return decodeMemoryWithin(allocator, bytes, null);
}

/// Like `decodeMemory`, but accepts any picture of at most `max_pixels`
/// pixels (wallpapers are far bigger than icons). Null keeps the icon limit
/// of `max_side` per side.
pub fn decodeMemoryWithin(allocator: std.mem.Allocator, bytes: []const u8, max_pixels: ?u64) !Image {
    var header = emptyHeader();
    if (c.png_image_begin_read_from_memory(&header, bytes.ptr, bytes.len) == 0) return error.InvalidPng;
    defer c.png_image_free(&header);
    return finishRead(allocator, &header, max_pixels);
}

fn emptyHeader() c.png_image {
    var header = std.mem.zeroes(c.png_image);
    header.version = c.PNG_IMAGE_VERSION;
    return header;
}

// Reads the pixels once the header has been parsed.
fn finishRead(allocator: std.mem.Allocator, header: *c.png_image, max_pixels: ?u64) !Image {
    if (header.width == 0 or header.height == 0) return error.InvalidPng;
    if (max_pixels) |limit| {
        if (@as(u64, header.width) * header.height > limit) return error.PngTooLarge;
    } else if (header.width > max_side or header.height > max_side) return error.PngTooLarge;

    header.format = c.PNG_FORMAT_RGBA;
    const length = @as(usize, header.width) * header.height * bytes_per_pixel;
    const rgba = try allocator.alloc(u8, length);
    errdefer allocator.free(rgba);
    if (c.png_image_finish_read(header, null, rgba.ptr, 0, null) == 0) return error.InvalidPng;
    return .{ .width = header.width, .height = header.height, .rgba = rgba };
}

/// A 2x1 PNG: one opaque red pixel, one half transparent green pixel. Shared
/// with the other image tests.
pub const test_png = [_]u8{
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0xf4, 0x22, 0x7f,
    0x8a, 0x00, 0x00, 0x00, 0x11, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0xf8, 0xcf, 0xc0, 0xf0,
    0x9f, 0xe1, 0x3f, 0x43, 0x03, 0x00, 0x10, 0x79, 0x03, 0x7e, 0x21, 0xc0, 0xfd, 0x8d, 0x00, 0x00,
    0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
};

test "a PNG in memory decodes to RGBA" {
    var image = try decodeMemory(std.testing.allocator, &test_png);
    defer image.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(u32, 2), image.width);
    try std.testing.expectEqual(@as(u32, 1), image.height);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, image.rgba[0..4]);
    try std.testing.expectEqual(@as(u8, 255), image.rgba[5]);
    try std.testing.expectEqual(@as(u8, 128), image.rgba[7]);
}

test "a larger pixel limit admits what the icon limit refuses" {
    try std.testing.expectError(error.PngTooLarge, decodeMemoryWithin(std.testing.allocator, &test_png, 1));
    var image = try decodeMemoryWithin(std.testing.allocator, &test_png, 2);
    image.deinit(std.testing.allocator);
}

test "bytes that are not a PNG are refused" {
    try std.testing.expectError(error.InvalidPng, decodeMemory(std.testing.allocator, "not a png at all"));
}

test "a PNG file decodes the same as one in memory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "icon.png", .data = &test_png });
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPathFile(std.testing.io, "icon.png", &buffer);
    buffer[length] = 0;

    var image = try decodeFile(std.testing.allocator, buffer[0..length :0]);
    defer image.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 2), image.width);
}
