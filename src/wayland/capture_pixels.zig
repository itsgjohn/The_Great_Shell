// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns the bytes a compositor copied an output into (its pixel format,
//! row stride, transform and y-inversion) into upright XRGB8888 pixels.
//! Plain Zig with no C, so it is tested without a compositor.

const std = @import("std");

/// Bytes of one 32-bit pixel, the only size the capture accepts.
pub const bytes_per_pixel = 4;

/// `wl_shm` format codes the capture can read. 0 and 1 are the two formats
/// every compositor has; the others are DRM fourcc codes ("AB24", "XB24").
pub const shm_argb8888: u32 = 0;
pub const shm_xrgb8888: u32 = 1;
pub const shm_abgr8888: u32 = 0x34324241;
pub const shm_xbgr8888: u32 = 0x34324258;

/// The byte order of a captured pixel, read as a little-endian `u32`.
pub const SourceFormat = enum {
    /// 0xXXRRGGBB, as the shell's own buffers.
    xrgb,
    /// 0xXXBBGGRR: red and blue swap places.
    xbgr,
};

/// The readable format behind a `wl_shm` code, or null.
pub fn formatFromShm(code: u32) ?SourceFormat {
    return switch (code) {
        shm_argb8888, shm_xrgb8888 => .xrgb,
        shm_abgr8888, shm_xbgr8888 => .xbgr,
        else => null,
    };
}

/// Ranks the formats a compositor offers: the shell's own order needs no
/// swapping, so it wins. Higher is better; 0 means unreadable.
pub fn formatPreference(code: u32) u8 {
    return switch (code) {
        shm_xrgb8888 => 4,
        shm_argb8888 => 3,
        shm_xbgr8888 => 2,
        shm_abgr8888 => 1,
        else => 0,
    };
}

/// A `wl_output.transform` value: how the compositor rotated and flipped
/// the picture to get the buffer.
pub const Transform = enum(u32) {
    normal = 0,
    rotate_90 = 1,
    rotate_180 = 2,
    rotate_270 = 3,
    flipped = 4,
    flipped_90 = 5,
    flipped_180 = 6,
    flipped_270 = 7,

    /// Unknown values count as normal rather than failing the capture.
    pub fn fromValue(value: u32) Transform {
        if (value > @backingInt(Transform.flipped_270)) return .normal;
        return @fromBackingInt(@intCast(value));
    }

    // Quarter turns counter-clockwise, as the protocol counts them.
    fn quarterTurns(self: Transform) u32 {
        return @backingInt(self) % 4;
    }

    fn isFlipped(self: Transform) bool {
        return @backingInt(self) >= @backingInt(Transform.flipped);
    }

    /// True when the buffer's width is the picture's height.
    pub fn swapsSides(self: Transform) bool {
        return self.quarterTurns() % 2 == 1;
    }
};

/// How the captured bytes are laid out.
pub const Layout = struct {
    /// Size of the buffer as the compositor filled it.
    width: u32,
    height: u32,
    /// Bytes from one row to the next, at least `width * 4`.
    stride: u32,
    format: SourceFormat,
    transform: Transform = .normal,
    /// The rows are stored bottom first (wlr-screencopy's `y_invert`).
    y_invert: bool = false,
};

/// Upright XRGB8888 pixels, row by row without padding. Free with `deinit`.
pub const Picture = struct {
    width: u32,
    height: u32,
    pixels: []u32,

    /// Frees the pixels with the allocator that made them.
    pub fn deinit(self: *Picture, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
        self.* = undefined;
    }
};

/// Copies `bytes` laid out as `layout` into a new upright picture. The
/// caller owns the result.
pub fn toUpright(allocator: std.mem.Allocator, bytes: []const u8, layout: Layout) !Picture {
    if (layout.stride < @as(u64, layout.width) * bytes_per_pixel) return error.BadStride;
    if (bytes.len < @as(u64, layout.stride) * layout.height) return error.BufferTooSmall;
    const swaps = layout.transform.swapsSides();
    const width = if (swaps) layout.height else layout.width;
    const height = if (swaps) layout.width else layout.height;
    const pixels = try allocator.alloc(u32, @as(usize, width) * height);
    errdefer allocator.free(pixels);

    for (0..height) |y| {
        for (0..width) |x| {
            const source = bufferPoint(layout.transform, width, height, @intCast(x), @intCast(y));
            const row = if (layout.y_invert) layout.height - 1 - source.y else source.y;
            const start = @as(usize, row) * layout.stride + @as(usize, source.x) * bytes_per_pixel;
            const value = std.mem.readInt(u32, bytes[start..][0..bytes_per_pixel], .little);
            pixels[y * width + x] = toXrgb(value, layout.format);
        }
    }
    return .{ .width = width, .height = height, .pixels = pixels };
}

const Point = struct { x: u32, y: u32 };

// Where the upright pixel (`x`, `y`) of a `width` x `height` picture landed
// in the buffer: flip first, then turn a quarter counter-clockwise at a time,
// as `wl_output.transform` describes.
fn bufferPoint(transform: Transform, width: u32, height: u32, x: u32, y: u32) Point {
    var point: Point = .{ .x = x, .y = y };
    var sides: Point = .{ .x = width, .y = height };
    if (transform.isFlipped()) point.x = sides.x - 1 - point.x;
    for (0..transform.quarterTurns()) |_| {
        // Built apart first: assigning in place would read half-updated fields.
        const turned: Point = .{ .x = point.y, .y = sides.x - 1 - point.x };
        const turned_sides: Point = .{ .x = sides.y, .y = sides.x };
        point = turned;
        sides = turned_sides;
    }
    return point;
}

// The top byte is ignored in XRGB, so it is cleared to keep the output tidy.
fn toXrgb(value: u32, format: SourceFormat) u32 {
    const opaque_rgb = value & 0x00ff_ffff;
    return switch (format) {
        .xrgb => opaque_rgb,
        .xbgr => (opaque_rgb & 0x00ff00) | ((opaque_rgb & 0xff) << 16) | (opaque_rgb >> 16),
    };
}

// A 2x1 buffer: a red pixel then a blue one, with two bytes of row padding.
fn testBytes() [10]u8 {
    return .{ 0x00, 0x00, 0xff, 0xff, 0xff, 0x00, 0x00, 0xff, 0xee, 0xee };
}

const red: u32 = 0xff0000;
const blue: u32 = 0x0000ff;

test "a plain buffer keeps its pixels and skips the row padding" {
    const bytes = testBytes();
    var picture = try toUpright(std.testing.allocator, &bytes, .{ .width = 2, .height = 1, .stride = 10, .format = .xrgb });
    defer picture.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u32, &.{ red, blue }, picture.pixels);
}

test "xbgr swaps red and blue" {
    const bytes = testBytes();
    var picture = try toUpright(std.testing.allocator, &bytes, .{ .width = 2, .height = 1, .stride = 10, .format = .xbgr });
    defer picture.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u32, &.{ blue, red }, picture.pixels);
}

test "a buffer turned a quarter is turned back upright" {
    const bytes = testBytes();
    var picture = try toUpright(std.testing.allocator, &bytes, .{ .width = 2, .height = 1, .stride = 10, .format = .xrgb, .transform = .rotate_90 });
    defer picture.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 1), picture.width);
    try std.testing.expectEqual(@as(u32, 2), picture.height);
    // Turning the upright column counter-clockwise put its top on the left.
    try std.testing.expectEqualSlices(u32, &.{ red, blue }, picture.pixels);
}

test "flipped and half-turned buffers mirror back" {
    const bytes = testBytes();
    var flipped = try toUpright(std.testing.allocator, &bytes, .{ .width = 2, .height = 1, .stride = 10, .format = .xrgb, .transform = .flipped });
    defer flipped.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u32, &.{ blue, red }, flipped.pixels);
    var turned = try toUpright(std.testing.allocator, &bytes, .{ .width = 2, .height = 1, .stride = 10, .format = .xrgb, .transform = .rotate_180 });
    defer turned.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u32, &.{ blue, red }, turned.pixels);
}

test "y-inverted rows are read bottom first" {
    // A 1x2 buffer: red on the first stored row, blue on the second.
    const bytes = [_]u8{ 0x00, 0x00, 0xff, 0x00, 0xff, 0x00, 0x00, 0x00 };
    var picture = try toUpright(std.testing.allocator, &bytes, .{ .width = 1, .height = 2, .stride = 4, .format = .xrgb, .y_invert = true });
    defer picture.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u32, &.{ blue, red }, picture.pixels);
}

test "every transform keeps every pixel" {
    const bytes = [_]u8{ 1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 4, 0, 0, 0, 5, 0, 0, 0, 6, 0, 0, 0 };
    for (0..8) |value| {
        const transform = Transform.fromValue(@intCast(value));
        var picture = try toUpright(std.testing.allocator, &bytes, .{ .width = 3, .height = 2, .stride = 12, .format = .xrgb, .transform = transform });
        defer picture.deinit(std.testing.allocator);
        var total: u32 = 0;
        for (picture.pixels) |pixel| total += pixel;
        try std.testing.expectEqual(@as(u32, 21), total);
    }
}

test "short buffers and strides are refused" {
    const bytes = testBytes();
    try std.testing.expectError(error.BadStride, toUpright(std.testing.allocator, &bytes, .{ .width = 2, .height = 1, .stride = 4, .format = .xrgb }));
    try std.testing.expectError(error.BufferTooSmall, toUpright(std.testing.allocator, &bytes, .{ .width = 2, .height = 2, .stride = 10, .format = .xrgb }));
}

test "formats map and rank" {
    try std.testing.expectEqual(SourceFormat.xbgr, formatFromShm(shm_xbgr8888).?);
    try std.testing.expectEqual(null, formatFromShm(0x30335258));
    try std.testing.expect(formatPreference(shm_xrgb8888) > formatPreference(shm_abgr8888));
    try std.testing.expectEqual(Transform.normal, Transform.fromValue(42));
}
