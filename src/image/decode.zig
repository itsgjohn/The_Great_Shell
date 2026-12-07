// SPDX-License-Identifier: GPL-3.0-or-later
//! Opens a picture file as RGBA, whatever its format: the first bytes say
//! whether it is a PNG, a JPEG or a WebP, so a wrong file extension does not
//! matter.

const std = @import("std");
const png = @import("png.zig");
const jpeg = @import("jpeg.zig");
const webp = @import("webp.zig");

/// A decoded picture, as the three decoders return it.
pub const Image = png.Image;

/// The picture formats the shell reads.
pub const Format = enum { png, jpeg, webp };

/// Most pixels a picture may hold (8K and a little more). Decoded RGBA takes
/// four bytes a pixel, so this caps one decode at about 150 MB.
pub const max_pixels: u64 = 36 * 1000 * 1000;
/// Largest file read from disk.
pub const max_file_bytes = 64 * 1024 * 1024;

const png_signature = "\x89PNG\r\n\x1a\n";
const jpeg_signature = "\xff\xd8\xff";
const webp_riff = "RIFF";
const webp_form = "WEBP";
const webp_form_offset = 8;
const webp_header_length = 12;

/// Names the format of `bytes` from its signature, or null when unknown.
pub fn sniff(bytes: []const u8) ?Format {
    if (std.mem.startsWith(u8, bytes, png_signature)) return .png;
    if (std.mem.startsWith(u8, bytes, jpeg_signature)) return .jpeg;
    if (bytes.len < webp_header_length) return null;
    const is_riff = std.mem.eql(u8, bytes[0..webp_riff.len], webp_riff);
    const is_webp = std.mem.eql(u8, bytes[webp_form_offset..][0..webp_form.len], webp_form);
    if (is_riff and is_webp) return .webp;
    return null;
}

/// Decodes the picture held in `bytes`. The caller owns the result.
pub fn decodeMemory(allocator: std.mem.Allocator, bytes: []const u8) !Image {
    const format = sniff(bytes) orelse return error.UnknownFormat;
    return switch (format) {
        .png => png.decodeMemoryWithin(allocator, bytes, max_pixels),
        .jpeg => jpeg.decodeMemory(allocator, bytes, max_pixels),
        .webp => webp.decodeMemory(allocator, bytes, max_pixels),
    };
}

/// Reads and decodes the picture file at `path`. The file's bytes are freed
/// before this returns; the caller owns the pixels.
pub fn decodeFile(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Image {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_file_bytes));
    defer allocator.free(bytes);
    return decodeMemory(allocator, bytes);
}

test "signatures name their formats" {
    try std.testing.expectEqual(Format.png, sniff(&png.test_png).?);
    try std.testing.expectEqual(Format.jpeg, sniff("\xff\xd8\xff\xe0 more").?);
    try std.testing.expectEqual(Format.webp, sniff("RIFF\x00\x00\x00\x00WEBPVP8L").?);
    try std.testing.expectEqual(@as(?Format, null), sniff("RIFF\x00\x00\x00\x00WAVEfmt "));
    try std.testing.expectEqual(@as(?Format, null), sniff("GIF89a"));
    try std.testing.expectEqual(@as(?Format, null), sniff(""));
}

test "each format decodes through the sniffer" {
    const pixels = [_]u8{ 10, 200, 30, 255, 10, 200, 30, 255, 10, 200, 30, 255, 10, 200, 30, 255 };

    var from_png = try decodeMemory(std.testing.allocator, &png.test_png);
    from_png.deinit(std.testing.allocator);

    const jpeg_bytes = try jpeg.encodeRgba(std.testing.allocator, &pixels, 2, 2);
    defer std.testing.allocator.free(jpeg_bytes);
    var from_jpeg = try decodeMemory(std.testing.allocator, jpeg_bytes);
    defer from_jpeg.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 2), from_jpeg.width);

    const webp_bytes = try webp.encodeLosslessRgba(std.testing.allocator, &pixels, 2, 2);
    defer std.testing.allocator.free(webp_bytes);
    var from_webp = try decodeMemory(std.testing.allocator, webp_bytes);
    defer from_webp.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u8, &pixels, from_webp.rgba);
}

test "an unknown format is refused" {
    try std.testing.expectError(error.UnknownFormat, decodeMemory(std.testing.allocator, "plain text"));
}
