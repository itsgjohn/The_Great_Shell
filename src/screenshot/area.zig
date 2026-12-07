// SPDX-License-Identifier: GPL-3.0-or-later
//! Rectangles and sizes for the screenshot tool: a rectangle from two drag
//! corners, hit tests, clamping to an output, and moving a rectangle from
//! surface (logical) pixels to captured pixels.

const std = @import("std");
const shapes = @import("../draw/shapes.zig");

/// A rectangle in whole pixels, as the drawing kit uses.
pub const Rect = shapes.Rect;

/// A position in whole pixels.
pub const Point = struct {
    x: i32,
    y: i32,
};

/// A width and height in pixels.
pub const Size = struct {
    width: u32,
    height: u32,
};

/// The rectangle spanned by two corners, in any order. Both corners lie
/// on its edge, so a drag from x 10 to x 20 is 10 pixels wide.
pub fn fromCorners(first: Point, second: Point) Rect {
    return .{
        .x = @min(first.x, second.x),
        .y = @min(first.y, second.y),
        .width = @abs(first.x - second.x),
        .height = @abs(first.y - second.y),
    };
}

/// True when the pixel at `x`, `y` (fractions dropped) lies inside `rect`.
pub fn contains(rect: Rect, x: f64, y: f64) bool {
    const column: i64 = @intFromFloat(@floor(x));
    const row: i64 = @intFromFloat(@floor(y));
    if (column < rect.x or row < rect.y) return false;
    return column < @as(i64, rect.x) + rect.width and row < @as(i64, rect.y) + rect.height;
}

/// True when `rect` covers no pixel.
pub fn isEmpty(rect: Rect) bool {
    return rect.width == 0 or rect.height == 0;
}

/// The part of `rect` that lies on an output of `size`; empty when none does.
pub fn clampTo(rect: Rect, size: Size) Rect {
    const left = std.math.clamp(@as(i64, rect.x), 0, size.width);
    const top = std.math.clamp(@as(i64, rect.y), 0, size.height);
    const right = std.math.clamp(@as(i64, rect.x) + rect.width, 0, size.width);
    const bottom = std.math.clamp(@as(i64, rect.y) + rect.height, 0, size.height);
    return .{
        .x = @intCast(left),
        .y = @intCast(top),
        .width = @intCast(@max(right - left, 0)),
        .height = @intCast(@max(bottom - top, 0)),
    };
}

/// `rect`, given on a surface of size `from`, on a picture of size `to`
/// (a scaled output captures more pixels than its surface has).
pub fn scaled(rect: Rect, from: Size, to: Size) Rect {
    if (from.width == 0 or from.height == 0) return rect;
    const left = scaleCoordinate(rect.x, from.width, to.width);
    const top = scaleCoordinate(rect.y, from.height, to.height);
    const right = scaleCoordinate(rect.x + @as(i32, @intCast(rect.width)), from.width, to.width);
    const bottom = scaleCoordinate(rect.y + @as(i32, @intCast(rect.height)), from.height, to.height);
    return .{ .x = left, .y = top, .width = @intCast(@max(right - left, 0)), .height = @intCast(@max(bottom - top, 0)) };
}

fn scaleCoordinate(value: i32, from: u32, to: u32) i32 {
    const product = @as(i64, value) * to;
    return @intCast(@divFloor(product + @divFloor(@as(i64, from), 2), from));
}

/// The pointer position `x`, `y` as a whole pixel inside `size`.
pub fn pixelAt(x: f64, y: f64, size: Size) Point {
    const max_x: f64 = @floatFromInt(size.width);
    const max_y: f64 = @floatFromInt(size.height);
    return .{
        .x = @intFromFloat(@floor(std.math.clamp(x, 0, max_x))),
        .y = @intFromFloat(@floor(std.math.clamp(y, 0, max_y))),
    };
}

test "corners in any order give the same rectangle" {
    const expected = Rect{ .x = 10, .y = 20, .width = 30, .height = 40 };
    try std.testing.expectEqual(expected, fromCorners(.{ .x = 10, .y = 20 }, .{ .x = 40, .y = 60 }));
    try std.testing.expectEqual(expected, fromCorners(.{ .x = 40, .y = 60 }, .{ .x = 10, .y = 20 }));
    try std.testing.expect(isEmpty(fromCorners(.{ .x = 5, .y = 5 }, .{ .x = 5, .y = 9 })));
}

test "a point is inside up to but not on the far edges" {
    const rect = Rect{ .x = 10, .y = 10, .width = 5, .height = 5 };
    try std.testing.expect(contains(rect, 10, 10));
    try std.testing.expect(contains(rect, 14.9, 14.9));
    try std.testing.expect(!contains(rect, 15, 12));
    try std.testing.expect(!contains(rect, 9.5, 12));
}

test "clamping keeps the part on the output" {
    const size = Size{ .width = 100, .height = 50 };
    try std.testing.expectEqual(Rect{ .x = 0, .y = 40, .width = 20, .height = 10 }, clampTo(.{ .x = -10, .y = 40, .width = 30, .height = 30 }, size));
    try std.testing.expect(isEmpty(clampTo(.{ .x = 200, .y = 0, .width = 5, .height = 5 }, size)));
}

test "a rectangle doubles on a doubled picture" {
    const rect = Rect{ .x = 10, .y = 5, .width = 20, .height = 7 };
    const twice = scaled(rect, .{ .width = 100, .height = 50 }, .{ .width = 200, .height = 100 });
    try std.testing.expectEqual(Rect{ .x = 20, .y = 10, .width = 40, .height = 14 }, twice);
    try std.testing.expectEqual(rect, scaled(rect, .{ .width = 100, .height = 50 }, .{ .width = 100, .height = 50 }));
}

test "pointer positions are kept on the output" {
    const size = Size{ .width = 100, .height = 50 };
    try std.testing.expectEqual(Point{ .x = 0, .y = 50 }, pixelAt(-3, 70, size));
    try std.testing.expectEqual(Point{ .x = 12, .y = 7 }, pixelAt(12.7, 7.2, size));
}
