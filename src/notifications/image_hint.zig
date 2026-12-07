// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns the raw pixels of an `image-data` hint into the RGBA image the cards
//! draw. Senders pick the layout (rows may be padded, alpha is optional), so
//! every size is checked before a byte is read.

const std = @import("std");
const notification = @import("notification.zig");

/// The fields of the hint's `(iiibiiay)` value.
pub const RawImage = struct {
    width: i32,
    height: i32,
    /// Bytes from the start of one row to the next.
    row_stride: i32,
    has_alpha: bool,
    bits_per_sample: i32,
    channels: i32,
    data: []const u8,
};

const bits_per_byte = 8;
const rgb_channels = 3;
const rgba_channels = 4;
const opaque_alpha = 255;

/// Copies `raw` into a new RGBA image owned by the caller (free its
/// `pixels`). Fails with `error.UnsupportedImage` for sizes or layouts the
/// shell does not handle (only 8 bits per sample, 3 or 4 channels, sides up
/// to `max_image_side`) and for data too short for what it claims.
pub fn convert(allocator: std.mem.Allocator, raw: RawImage) !notification.Image {
    const layout = try checkLayout(raw);
    const pixels = try allocator.alloc(u8, notification.imageByteCount(layout.width, layout.height));
    errdefer allocator.free(pixels);
    for (0..layout.height) |row| {
        const source_row = raw.data[row * layout.row_stride ..];
        const target_row = pixels[row * layout.width * rgba_channels ..];
        copyRow(source_row, target_row, layout.width, layout.channels);
    }
    return .{ .width = @intCast(layout.width), .height = @intCast(layout.height), .pixels = pixels };
}

const Layout = struct {
    width: usize,
    height: usize,
    row_stride: usize,
    channels: usize,
};

fn checkLayout(raw: RawImage) error{UnsupportedImage}!Layout {
    if (raw.bits_per_sample != bits_per_byte) return error.UnsupportedImage;
    if (raw.channels != rgb_channels and raw.channels != rgba_channels) return error.UnsupportedImage;
    if (!sideIsValid(raw.width) or !sideIsValid(raw.height)) return error.UnsupportedImage;
    if (raw.row_stride <= 0) return error.UnsupportedImage;
    const layout = Layout{
        .width = @intCast(raw.width),
        .height = @intCast(raw.height),
        .row_stride = @intCast(raw.row_stride),
        .channels = @intCast(raw.channels),
    };
    // The last row needs no padding, so only its pixels must be there.
    const needed = (layout.height - 1) * layout.row_stride + layout.width * layout.channels;
    if (layout.row_stride < layout.width * layout.channels) return error.UnsupportedImage;
    if (raw.data.len < needed) return error.UnsupportedImage;
    return layout;
}

fn sideIsValid(side: i32) bool {
    return side > 0 and side <= notification.max_image_side;
}

fn copyRow(source: []const u8, target: []u8, width: usize, channels: usize) void {
    for (0..width) |column| {
        const from = column * channels;
        const to = column * rgba_channels;
        @memcpy(target[to..][0..rgb_channels], source[from..][0..rgb_channels]);
        target[to + rgb_channels] = if (channels == rgba_channels) source[from + rgb_channels] else opaque_alpha;
    }
}

test "rgb pixels get an opaque alpha" {
    const data = [_]u8{ 1, 2, 3, 4, 5, 6 };
    const image = try convert(std.testing.allocator, .{
        .width = 2,
        .height = 1,
        .row_stride = 6,
        .has_alpha = false,
        .bits_per_sample = 8,
        .channels = 3,
        .data = &data,
    });
    defer std.testing.allocator.free(image.pixels);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 255, 4, 5, 6, 255 }, image.pixels);
}

test "rgba pixels are copied and row padding is skipped" {
    const data = [_]u8{ 1, 2, 3, 4, 99, 99, 5, 6, 7, 8 };
    const image = try convert(std.testing.allocator, .{
        .width = 1,
        .height = 2,
        .row_stride = 6,
        .has_alpha = true,
        .bits_per_sample = 8,
        .channels = 4,
        .data = &data,
    });
    defer std.testing.allocator.free(image.pixels);
    try std.testing.expectEqual(@as(u32, 1), image.width);
    try std.testing.expectEqual(@as(u32, 2), image.height);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 5, 6, 7, 8 }, image.pixels);
}

test "bad layouts are refused" {
    const data: [16]u8 = @splat(0);
    const good = RawImage{ .width = 2, .height = 2, .row_stride = 8, .has_alpha = true, .bits_per_sample = 8, .channels = 4, .data = &data };
    var wrong_bits = good;
    wrong_bits.bits_per_sample = 16;
    var wrong_channels = good;
    wrong_channels.channels = 2;
    var too_wide = good;
    too_wide.width = notification.max_image_side + 1;
    var short_stride = good;
    short_stride.row_stride = 4;
    var too_short = good;
    too_short.data = data[0..10];
    var empty = good;
    empty.height = 0;
    for ([_]RawImage{ wrong_bits, wrong_channels, too_wide, short_stride, too_short, empty }) |raw| {
        try std.testing.expectError(error.UnsupportedImage, convert(std.testing.allocator, raw));
    }
}
