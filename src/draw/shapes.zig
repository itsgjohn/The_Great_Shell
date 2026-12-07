// SPDX-License-Identifier: GPL-3.0-or-later
//! Filled shapes with smooth edges: rectangles, rounded rectangles and circles.

const std = @import("std");
const Rgb = @import("../theme.zig").Rgb;
const Canvas = @import("canvas.zig").Canvas;

/// Coverage of a pixel that lies completely inside a shape.
const full_coverage = 255;

/// A rectangle. The position is signed so a shape can hang over any canvas edge.
pub const Rect = struct {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
};

/// Fills `rect` with `colour`. Parts outside the canvas are skipped.
pub fn fillRect(canvas: Canvas, rect: Rect, colour: Rgb) void {
    var row: u32 = 0;
    while (row < rect.height) : (row += 1) {
        const y = rowPosition(rect.y, row) orelse return;
        canvas.fillSpan(rect.x, y, rect.width, colour);
    }
}

/// Fills `rect` with corners rounded by `radius` pixels. A radius larger than
/// half the shorter side is reduced to that, which gives a pill shape.
pub fn fillRoundedRect(canvas: Canvas, rect: Rect, radius: u32, colour: Rgb) void {
    const corner = @min(radius, @min(rect.width, rect.height) / 2);
    var row: u32 = 0;
    while (row < rect.height) : (row += 1) {
        const y = rowPosition(rect.y, row) orelse return;
        const in_corner_band = row < corner or row >= rect.height - corner;
        if (in_corner_band) {
            fillCornerRow(canvas, rect, corner, row, y, colour);
        } else {
            canvas.fillSpan(rect.x, y, rect.width, colour);
        }
    }
}

/// Fills the largest circle that fits in `rect`, centred in it.
pub fn fillCircle(canvas: Canvas, rect: Rect, colour: Rgb) void {
    const diameter = @min(rect.width, rect.height);
    const square: Rect = .{
        .x = offset(rect.x, (rect.width - diameter) / 2),
        .y = offset(rect.y, (rect.height - diameter) / 2),
        .width = diameter,
        .height = diameter,
    };
    fillRoundedRect(canvas, square, diameter / 2, colour);
}

// Returns `start + distance`, stopping at the largest position instead of
// overflowing. Shapes that far away are off the canvas anyway.
fn offset(start: i32, distance: u32) i32 {
    const moved = @as(i64, start) + distance;
    return @intCast(@min(moved, std.math.maxInt(i32)));
}

// Returns the canvas row for row `row` of a shape starting at `top`, or null
// once the row is below the canvas (all later rows are too). Rows above the
// canvas are returned as they are; `fillSpan` and `blendPixel` ignore them.
fn rowPosition(top: i32, row: u32) ?i32 {
    const y = @as(i64, top) + row;
    if (y > std.math.maxInt(i32)) return null;
    return @intCast(y);
}

// Draws one row that crosses the rounded corners: the straight middle part is
// filled in one go, and only the pixels next to the corners are blended.
fn fillCornerRow(canvas: Canvas, rect: Rect, corner: u32, row: u32, y: i32, colour: Rgb) void {
    const middle_width = rect.width - 2 * corner;
    canvas.fillSpan(offset(rect.x, corner), y, middle_width, colour);

    var step: u32 = 0;
    while (step < corner) : (step += 1) {
        const left = step;
        const right = rect.width - 1 - step;
        blendCornerPixel(canvas, rect, corner, left, row, y, colour);
        blendCornerPixel(canvas, rect, corner, right, row, y, colour);
    }
}

fn blendCornerPixel(canvas: Canvas, rect: Rect, corner: u32, column: u32, row: u32, y: i32, colour: Rgb) void {
    const coverage = cornerCoverage(rect.width, rect.height, corner, column, row);
    if (coverage == 0) return;
    canvas.blendPixel(offset(rect.x, column), y, colour, coverage);
}

/// How much of the pixel at `column`, `row` (relative to the rectangle) is
/// inside the rounded rectangle, from 0 to 255.
///
/// Each corner is a quarter of a circle of radius `corner`. We measure how far
/// the pixel centre is from the centre of its nearest corner circle (zero in
/// the straight parts). A pixel centre exactly on the circle edge is half
/// covered, and the coverage changes by one over one pixel of distance, which
/// gives an edge about one pixel wide.
pub fn cornerCoverage(width: u32, height: u32, corner: u32, column: u32, row: u32) u8 {
    const radius: f32 = @floatFromInt(corner);
    const centre_x = pixelCentre(column);
    const centre_y = pixelCentre(row);
    const outside_x = @max(radius - centre_x, centre_x - (@as(f32, @floatFromInt(width)) - radius), 0);
    const outside_y = @max(radius - centre_y, centre_y - (@as(f32, @floatFromInt(height)) - radius), 0);

    const distance = @sqrt(outside_x * outside_x + outside_y * outside_y);
    const coverage = std.math.clamp(radius - distance + 0.5, 0, 1);
    return @intFromFloat(@round(coverage * full_coverage));
}

// The middle of a pixel, which is where we sample the shape.
fn pixelCentre(index: u32) f32 {
    return @as(f32, @floatFromInt(index)) + 0.5;
}

const white: Rgb = .{ .red = 0xff, .green = 0xff, .blue = 0xff };
const on: u32 = 0x00ffffff;
const test_size = 10;

fn testCanvas(pixels: *[test_size * test_size]u32) Canvas {
    @memset(pixels, 0);
    return .{ .pixels = pixels, .width = test_size, .height = test_size };
}

fn pixelAt(pixels: []const u32, x: u32, y: u32) u32 {
    return pixels[y * test_size + x];
}

test "a rectangle fills exactly its pixels" {
    var pixels: [test_size * test_size]u32 = undefined;
    const canvas = testCanvas(&pixels);

    fillRect(canvas, .{ .x = 2, .y = 3, .width = 4, .height = 2 }, white);

    for (0..test_size) |y| {
        for (0..test_size) |x| {
            const inside = x >= 2 and x < 6 and y >= 3 and y < 5;
            try std.testing.expectEqual(if (inside) on else 0, pixelAt(&pixels, @intCast(x), @intCast(y)));
        }
    }
}

test "a rectangle hanging over any edge is clipped" {
    var pixels: [test_size * test_size]u32 = undefined;
    const canvas = testCanvas(&pixels);

    fillRect(canvas, .{ .x = -3, .y = -3, .width = 5, .height = 5 }, white);
    try std.testing.expectEqual(on, pixelAt(&pixels, 1, 1));
    try std.testing.expectEqual(@as(u32, 0), pixelAt(&pixels, 2, 2));

    const canvas_again = testCanvas(&pixels);
    fillRect(canvas_again, .{ .x = 8, .y = 8, .width = 50, .height = 50 }, white);
    try std.testing.expectEqual(on, pixelAt(&pixels, 9, 9));
    try std.testing.expectEqual(@as(u32, 0), pixelAt(&pixels, 7, 9));

    // Entirely outside, and at extreme positions: must not crash or write.
    const canvas_third = testCanvas(&pixels);
    fillRect(canvas_third, .{ .x = 100, .y = 0, .width = 5, .height = 5 }, white);
    fillRect(canvas_third, .{ .x = 0, .y = -100, .width = 5, .height = 5 }, white);
    fillRect(canvas_third, .{ .x = std.math.minInt(i32), .y = std.math.maxInt(i32), .width = std.math.maxInt(u32), .height = 3 }, white);
    fillRoundedRect(canvas_third, .{ .x = std.math.maxInt(i32), .y = -5, .width = 20, .height = 20 }, 8, white);
    for (pixels) |pixel| try std.testing.expectEqual(@as(u32, 0), pixel);
}

test "rounded corners are untouched, blended or full in the right places" {
    var pixels: [test_size * test_size]u32 = undefined;
    const canvas = testCanvas(&pixels);

    fillRoundedRect(canvas, .{ .x = 0, .y = 0, .width = test_size, .height = test_size }, 4, white);

    // The very corner is outside the circle.
    try std.testing.expectEqual(@as(u32, 0), pixelAt(&pixels, 0, 0));
    try std.testing.expectEqual(@as(u32, 0), pixelAt(&pixels, 9, 9));
    // A pixel on the curve is only partly covered.
    const edge = pixelAt(&pixels, 1, 1);
    try std.testing.expect(edge != 0 and edge != on);
    // Straight edges and the centre are fully covered.
    try std.testing.expectEqual(on, pixelAt(&pixels, 4, 0));
    try std.testing.expectEqual(on, pixelAt(&pixels, 0, 5));
    try std.testing.expectEqual(on, pixelAt(&pixels, 5, 5));
}

test "a radius of zero gives the same pixels as a plain rectangle" {
    var rounded: [test_size * test_size]u32 = undefined;
    var plain: [test_size * test_size]u32 = undefined;
    const rect: Rect = .{ .x = 1, .y = 2, .width = 7, .height = 6 };

    fillRoundedRect(testCanvas(&rounded), rect, 0, white);
    fillRect(testCanvas(&plain), rect, white);

    try std.testing.expectEqualSlices(u32, &plain, &rounded);
}

test "a too large radius is reduced to half the shorter side" {
    var huge: [test_size * test_size]u32 = undefined;
    var half: [test_size * test_size]u32 = undefined;
    const rect: Rect = .{ .x = 0, .y = 2, .width = 10, .height = 6 };

    fillRoundedRect(testCanvas(&huge), rect, 1000, white);
    fillRoundedRect(testCanvas(&half), rect, 3, white);

    try std.testing.expectEqualSlices(u32, &half, &huge);
}

test "a circle is full in the centre and untouched outside" {
    var pixels: [test_size * test_size]u32 = undefined;
    const canvas = testCanvas(&pixels);

    fillCircle(canvas, .{ .x = 0, .y = 0, .width = test_size, .height = test_size }, white);

    try std.testing.expectEqual(on, pixelAt(&pixels, 5, 5));
    try std.testing.expectEqual(on, pixelAt(&pixels, 4, 4));
    try std.testing.expectEqual(@as(u32, 0), pixelAt(&pixels, 0, 0));
    try std.testing.expectEqual(@as(u32, 0), pixelAt(&pixels, 9, 0));
}
