// SPDX-License-Identifier: GPL-3.0-or-later
//! Anti-aliased lines with round ends and filled circles at any position,
//! for the analog clock's hands and ticks.

const std = @import("std");
const Rgb = @import("../theme.zig").Rgb;
const Canvas = @import("canvas.zig").Canvas;

const full_coverage = 255;

/// A point in canvas pixels, fractions allowed.
pub const Point = struct {
    x: f32,
    y: f32,
};

/// Draws a line from `from` to `to`, `thickness` pixels wide, with round
/// ends. A zero length line is a dot.
pub fn drawLine(canvas: Canvas, from: Point, to: Point, thickness: f32, colour: Rgb) void {
    const radius = thickness / 2;
    const left = @min(from.x, to.x) - radius - 1;
    const right = @max(from.x, to.x) + radius + 1;
    const top = @min(from.y, to.y) - radius - 1;
    const bottom = @max(from.y, to.y) + radius + 1;
    var row: i32 = clampedFloor(top, canvas.height);
    const last_row = clampedFloor(bottom, canvas.height);
    while (row <= last_row) : (row += 1) {
        var column: i32 = clampedFloor(left, canvas.width);
        const last_column = clampedFloor(right, canvas.width);
        while (column <= last_column) : (column += 1) {
            const centre = Point{ .x = @as(f32, @floatFromInt(column)) + 0.5, .y = @as(f32, @floatFromInt(row)) + 0.5 };
            const distance = distanceToSegment(centre, from, to);
            blendByDistance(canvas, column, row, distance, radius, colour);
        }
    }
}

/// Fills a circle of `radius` around `centre`.
pub fn fillDisc(canvas: Canvas, centre: Point, radius: f32, colour: Rgb) void {
    drawLine(canvas, centre, centre, radius * 2, colour);
}

// The pixel is fully covered when its centre is half a pixel inside the
// edge and not at all half a pixel outside it, so the edge is one pixel wide.
fn blendByDistance(canvas: Canvas, column: i32, row: i32, distance: f32, radius: f32, colour: Rgb) void {
    const coverage = std.math.clamp(radius - distance + 0.5, 0, 1);
    if (coverage <= 0) return;
    canvas.blendPixel(column, row, colour, @intFromFloat(@round(coverage * full_coverage)));
}

// A coordinate as a pixel index, kept inside `0 ..= limit`.
fn clampedFloor(value: f32, limit: u32) i32 {
    const largest: f32 = @floatFromInt(limit);
    return @intFromFloat(std.math.clamp(@floor(value), 0, largest));
}

fn distanceToSegment(point: Point, from: Point, to: Point) f32 {
    const dx = to.x - from.x;
    const dy = to.y - from.y;
    const length_squared = dx * dx + dy * dy;
    if (length_squared == 0) return std.math.hypot(point.x - from.x, point.y - from.y);
    const along = ((point.x - from.x) * dx + (point.y - from.y) * dy) / length_squared;
    const clamped = std.math.clamp(along, 0, 1);
    return std.math.hypot(point.x - (from.x + clamped * dx), point.y - (from.y + clamped * dy));
}

const test_size = 20;
const black: Rgb = .{ .red = 0, .green = 0, .blue = 0 };
const white: Rgb = .{ .red = 255, .green = 255, .blue = 255 };

test "a horizontal line covers its pixels and leaves the rest" {
    var pixels: [test_size * test_size]u32 = @splat(black.toXrgb());
    const canvas = Canvas{ .pixels = &pixels, .width = test_size, .height = test_size };
    drawLine(canvas, .{ .x = 4, .y = 10 }, .{ .x = 15, .y = 10 }, 2, white);
    // Rows 9 and 10 are the line's two pixels of thickness.
    try std.testing.expectEqual(white.toXrgb(), pixels[9 * test_size + 10]);
    try std.testing.expectEqual(white.toXrgb(), pixels[10 * test_size + 10]);
    try std.testing.expectEqual(black.toXrgb(), pixels[5 * test_size + 10]);
    try std.testing.expectEqual(black.toXrgb(), pixels[15 * test_size + 10]);
}

test "a line half a pixel off the grid blends its edge" {
    var pixels: [test_size * test_size]u32 = @splat(black.toXrgb());
    const canvas = Canvas{ .pixels = &pixels, .width = test_size, .height = test_size };
    drawLine(canvas, .{ .x = 4, .y = 10.5 }, .{ .x = 15, .y = 10.5 }, 1, white);
    const middle = Rgb.fromXrgb(pixels[10 * test_size + 10]);
    try std.testing.expectEqual(@as(u8, 255), middle.red);
    const edge = Rgb.fromXrgb(pixels[9 * test_size + 10]);
    try std.testing.expectEqual(@as(u8, 0), edge.red);
}

test "a disc is solid inside, soft at the rim and empty outside" {
    var pixels: [test_size * test_size]u32 = @splat(black.toXrgb());
    const canvas = Canvas{ .pixels = &pixels, .width = test_size, .height = test_size };
    fillDisc(canvas, .{ .x = 10, .y = 10 }, 5, white);
    try std.testing.expectEqual(white.toXrgb(), pixels[10 * test_size + 10]);
    try std.testing.expectEqual(black.toXrgb(), pixels[10 * test_size + 17]);
    try std.testing.expectEqual(black.toXrgb(), pixels[0]);
}

test "shapes hanging over the canvas edge do not crash" {
    var pixels: [test_size * test_size]u32 = @splat(black.toXrgb());
    const canvas = Canvas{ .pixels = &pixels, .width = test_size, .height = test_size };
    drawLine(canvas, .{ .x = -50, .y = -50 }, .{ .x = 80, .y = 90 }, 3, white);
    fillDisc(canvas, .{ .x = -2, .y = 25 }, 6, white);
}
