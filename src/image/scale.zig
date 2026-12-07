// SPDX-License-Identifier: GPL-3.0-or-later
//! Resizes straight-alpha RGBA pictures to a square or a rectangle. Each output pixel is the
//! average of the source pixels it covers (a box filter), which is cheap and
//! looks fine for shrinking icons; when enlarging it repeats pixels.

const std = @import("std");

/// Bytes per RGBA pixel.
const bytes_per_pixel = 4;
const opaque_alpha: u32 = 255;

/// Returns a new `size` x `size` copy of the `width` x `height` picture
/// `rgba`. A non-square source is stretched. The caller frees the result.
pub fn scaleToSquare(allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32, size: u32) ![]u8 {
    return scaleToSize(allocator, rgba, width, height, size, size);
}

/// Returns a new `out_width` x `out_height` copy of the `width` x `height`
/// picture `rgba`, stretched to fit. The caller frees the result.
pub fn scaleToSize(allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32, out_width: u32, out_height: u32) ![]u8 {
    if (width == 0 or height == 0 or out_width == 0 or out_height == 0) return error.EmptyImage;
    if (rgba.len != @as(usize, width) * height * bytes_per_pixel) return error.SizeMismatch;

    const output = try allocator.alloc(u8, @as(usize, out_width) * out_height * bytes_per_pixel);
    errdefer allocator.free(output);
    for (0..out_height) |row| {
        for (0..out_width) |column| {
            const pixel = averageArea(rgba, .{ .width = width, .height = height }, .{ .width = out_width, .height = out_height }, @intCast(column), @intCast(row));
            const start = (row * out_width + column) * bytes_per_pixel;
            @memcpy(output[start..][0..bytes_per_pixel], &pixel);
        }
    }
    return output;
}

const Dimensions = struct { width: u32, height: u32 };

// The source range [first, end) along one axis that output pixel `index`
// covers. It always holds at least one source pixel.
fn sourceRange(source_length: u32, size: u32, index: u32) struct { first: u32, end: u32 } {
    const first: u32 = @intCast(@as(u64, index) * source_length / size);
    const exact_end: u32 = @intCast((@as(u64, index + 1) * source_length + size - 1) / size);
    return .{ .first = first, .end = @min(@max(exact_end, first + 1), source_length) };
}

// Averages the source pixels behind output pixel `column`, `row`. Colours are
// weighted by alpha so a transparent pixel's hidden colour cannot tint the
// result.
fn averageArea(rgba: []const u8, source: Dimensions, target: Dimensions, column: u32, row: u32) [bytes_per_pixel]u8 {
    const width = source.width;
    const across = sourceRange(width, target.width, column);
    const down = sourceRange(source.height, target.height, row);
    var weighted: [3]u64 = @splat(0);
    var alpha_sum: u64 = 0;
    var count: u64 = 0;
    for (down.first..down.end) |y| {
        for (across.first..across.end) |x| {
            const start = (y * width + x) * bytes_per_pixel;
            const alpha: u64 = rgba[start + 3];
            for (0..3) |channel| weighted[channel] += @as(u64, rgba[start + channel]) * alpha;
            alpha_sum += alpha;
            count += 1;
        }
    }
    if (alpha_sum == 0) return .{ 0, 0, 0, 0 };
    const alpha_average: u32 = @intCast((alpha_sum + count / 2) / count);
    var pixel: [bytes_per_pixel]u8 = undefined;
    for (0..3) |channel| pixel[channel] = @intCast((weighted[channel] + alpha_sum / 2) / alpha_sum);
    pixel[3] = @intCast(@min(alpha_average, opaque_alpha));
    return pixel;
}

test "the output holds size * size pixels" {
    const source: [16]u8 = @splat(255);
    const output = try scaleToSquare(std.testing.allocator, &source, 2, 2, 3);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqual(@as(usize, 36), output.len);
}

test "a rectangle target keeps each axis apart" {
    const source = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 255 };
    const output = try scaleToSize(std.testing.allocator, &source, 2, 1, 2, 3);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqual(@as(usize, 24), output.len);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, output[16..20]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, output[20..24]);
}

test "enlarging repeats pixels" {
    const source = [_]u8{ 255, 0, 0, 255, 0, 0, 255, 255 };
    const output = try scaleToSquare(std.testing.allocator, &source, 2, 1, 4);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, output[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, output[4..8]);
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, output[8..12]);
    // Row 3 repeats row 0.
    try std.testing.expectEqualSlices(u8, output[0..16], output[48..64]);
}

test "shrinking averages the covered pixels" {
    const source = [_]u8{ 0, 0, 0, 255, 100, 100, 100, 255, 200, 200, 200, 255, 100, 100, 100, 255 };
    const output = try scaleToSquare(std.testing.allocator, &source, 2, 2, 1);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u8, &.{ 100, 100, 100, 255 }, output);
}

test "transparent pixels do not tint the colour" {
    const source = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 0 };
    const output = try scaleToSquare(std.testing.allocator, &source, 2, 1, 1);
    defer std.testing.allocator.free(output);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 128 }, output);
}

test "an empty or mismatched source is refused" {
    const source: [4]u8 = @splat(0);
    try std.testing.expectError(error.EmptyImage, scaleToSquare(std.testing.allocator, &source, 0, 1, 2));
    try std.testing.expectError(error.EmptyImage, scaleToSquare(std.testing.allocator, &source, 1, 1, 0));
    try std.testing.expectError(error.SizeMismatch, scaleToSquare(std.testing.allocator, &source, 2, 2, 2));
}
