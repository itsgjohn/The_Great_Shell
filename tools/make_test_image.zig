// SPDX-License-Identifier: GPL-3.0-or-later
//! Writes a tiny two-colour test picture for the wallpaper check: the left
//! half one colour, the right half another. The check needs images in all
//! three formats and no image downloads, so this makes them at check time.
//!
//! Usage: make-test-image <png|jpeg|webp> <out file> <width> <height> <left rrggbb> <right rrggbb>
//! PNG is written here with stored (uncompressed) deflate blocks, which is
//! plenty for a picture of a few kilobytes; JPEG and WebP use the shell's
//! own wrappers around libjpeg and libwebp.

const std = @import("std");
const images = @import("shell_images");

const bytes_per_pixel = 4;
const hex_digits_per_colour = 6;
const png_signature = "\x89PNG\r\n\x1a\n";
const bit_depth_8 = 8;
const colour_type_rgba = 6;
/// A stored deflate block holds at most this many bytes.
const max_stored_block = 65535;
/// zlib header for "deflate, 32 KiB window, no dictionary, fastest".
const zlib_header = [_]u8{ 0x78, 0x01 };
const filter_none = 0;

/// Program name plus the six arguments.
const argument_count = 7;

const Format = enum { png, jpeg, webp };

const Colour = struct { red: u8, green: u8, blue: u8 };

/// Parses `rrggbb`.
fn parseColour(text: []const u8) !Colour {
    if (text.len != hex_digits_per_colour) return error.BadColour;
    return .{
        .red = try std.fmt.parseInt(u8, text[0..2], 16),
        .green = try std.fmt.parseInt(u8, text[2..4], 16),
        .blue = try std.fmt.parseInt(u8, text[4..6], 16),
    };
}

/// Straight RGBA pixels: `left` on the left half, `right` on the right half.
/// The caller frees the result.
fn makePixels(allocator: std.mem.Allocator, width: u32, height: u32, left: Colour, right: Colour) ![]u8 {
    const pixels = try allocator.alloc(u8, @as(usize, width) * height * bytes_per_pixel);
    for (0..height) |row| {
        for (0..width) |column| {
            const colour = if (column < width / 2) left else right;
            const offset = (row * width + column) * bytes_per_pixel;
            pixels[offset] = colour.red;
            pixels[offset + 1] = colour.green;
            pixels[offset + 2] = colour.blue;
            pixels[offset + 3] = 255;
        }
    }
    return pixels;
}

fn appendChunk(out: *std.ArrayList(u8), allocator: std.mem.Allocator, kind: *const [4]u8, data: []const u8) !void {
    var length: [4]u8 = undefined;
    std.mem.writeInt(u32, &length, @intCast(data.len), .big);
    try out.appendSlice(allocator, &length);
    try out.appendSlice(allocator, kind);
    try out.appendSlice(allocator, data);
    var crc = std.hash.Crc32.init();
    crc.update(kind);
    crc.update(data);
    var checksum: [4]u8 = undefined;
    std.mem.writeInt(u32, &checksum, crc.final(), .big);
    try out.appendSlice(allocator, &checksum);
}

/// The zlib stream for `raw`, using stored blocks only.
fn zlibStored(allocator: std.mem.Allocator, raw: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, &zlib_header);
    var start: usize = 0;
    while (start < raw.len or start == 0) {
        const length: u16 = @intCast(@min(raw.len - start, max_stored_block));
        const is_last = start + length == raw.len;
        try out.append(allocator, if (is_last) 1 else 0);
        var sizes: [4]u8 = undefined;
        std.mem.writeInt(u16, sizes[0..2], length, .little);
        std.mem.writeInt(u16, sizes[2..4], ~length, .little);
        try out.appendSlice(allocator, &sizes);
        try out.appendSlice(allocator, raw[start .. start + length]);
        start += length;
        if (is_last) break;
    }
    var adler: [4]u8 = undefined;
    std.mem.writeInt(u32, &adler, std.hash.Adler32.hash(raw), .big);
    try out.appendSlice(allocator, &adler);
    return out.toOwnedSlice(allocator);
}

/// Encodes straight RGBA pixels as a PNG. The caller frees the result.
fn encodePng(allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32) ![]u8 {
    const row_bytes = @as(usize, width) * bytes_per_pixel;
    const raw = try allocator.alloc(u8, (row_bytes + 1) * height);
    defer allocator.free(raw);
    for (0..height) |row| {
        const start = row * (row_bytes + 1);
        raw[start] = filter_none;
        @memcpy(raw[start + 1 ..][0..row_bytes], rgba[row * row_bytes ..][0..row_bytes]);
    }
    const compressed = try zlibStored(allocator, raw);
    defer allocator.free(compressed);

    var header: [13]u8 = undefined;
    std.mem.writeInt(u32, header[0..4], width, .big);
    std.mem.writeInt(u32, header[4..8], height, .big);
    header[8] = bit_depth_8;
    header[9] = colour_type_rgba;
    header[10] = 0; // deflate
    header[11] = 0; // adaptive filtering
    header[12] = 0; // no interlace

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, png_signature);
    try appendChunk(&out, allocator, "IHDR", &header);
    try appendChunk(&out, allocator, "IDAT", compressed);
    try appendChunk(&out, allocator, "IEND", "");
    return out.toOwnedSlice(allocator);
}

fn encode(allocator: std.mem.Allocator, format: Format, rgba: []const u8, width: u32, height: u32) ![]u8 {
    return switch (format) {
        .png => encodePng(allocator, rgba, width, height),
        .jpeg => images.jpeg.encodeRgba(allocator, rgba, width, height),
        .webp => images.webp.encodeLosslessRgba(allocator, rgba, width, height),
    };
}

/// Reads the arguments and writes the picture file.
pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != argument_count) return usage();
    const format_word = args[1];
    const out_path = args[2];
    const width_word = args[3];
    const height_word = args[4];
    const left_word = args[5];
    const right_word = args[6];

    const format = std.meta.stringToEnum(Format, format_word) orelse return usage();
    const width = try std.fmt.parseInt(u32, width_word, 10);
    const height = try std.fmt.parseInt(u32, height_word, 10);
    const pixels = try makePixels(allocator, width, height, try parseColour(left_word), try parseColour(right_word));
    defer allocator.free(pixels);
    const bytes = try encode(allocator, format, pixels, width, height);
    defer allocator.free(bytes);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = out_path, .data = bytes });
}

fn usage() error{BadUsage} {
    std.log.err("usage: make-test-image <png|jpeg|webp> <out file> <width> <height> <left rrggbb> <right rrggbb>", .{});
    return error.BadUsage;
}

test "a made PNG is a valid picture of the right size" {
    const pixels = try makePixels(std.testing.allocator, 4, 2, .{ .red = 255, .green = 0, .blue = 0 }, .{ .red = 0, .green = 0, .blue = 255 });
    defer std.testing.allocator.free(pixels);
    const bytes = try encodePng(std.testing.allocator, pixels, 4, 2);
    defer std.testing.allocator.free(bytes);
    try std.testing.expect(std.mem.startsWith(u8, bytes, png_signature));
    try std.testing.expectEqualStrings("IHDR", bytes[12..16]);
    try std.testing.expectEqual(@as(u32, 4), std.mem.readInt(u32, bytes[16..20], .big));
}

test "colours parse from hex" {
    const colour = try parseColour("102030");
    try std.testing.expectEqual(@as(u8, 0x20), colour.green);
    try std.testing.expectError(error.BadColour, parseColour("12"));
}
