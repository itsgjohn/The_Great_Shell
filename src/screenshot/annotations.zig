// SPDX-License-Identifier: GPL-3.0-or-later
//! The marks drawn on a selected region before it is saved: rectangles,
//! arrows, pen strokes and redactions (pixelated blocks). Points are kept
//! in the region's own surface pixels, so the same marks can be drawn on
//! the overlay and, scaled, on the captured picture that is saved.

const std = @import("std");
const Rgb = @import("../theme.zig").Rgb;
const Canvas = @import("../draw/canvas.zig").Canvas;
const lines = @import("../draw/lines.zig");

/// A point in region pixels, fractions allowed.
pub const Point = lines.Point;

/// What a drag draws.
pub const Tool = enum { rect, arrow, pen, redact };

/// Most marks one picture keeps; more is never needed on a screenshot.
pub const max_marks = 64;
/// Most pen points over all strokes; a long stroke stops growing after it.
pub const max_pen_points = 8192;
/// Length of each side of an arrow head, in multiples of the line width.
const arrow_head_widths = 4;
/// Half the angle between the two sides of an arrow head.
const arrow_head_angle = std.math.pi / 6.0;

/// One mark. A pen stroke's points are `points[first_point..][0..point_count]`.
pub const Mark = struct {
    tool: Tool,
    start: Point,
    end: Point,
    first_point: usize = 0,
    point_count: usize = 0,
};

/// How marks look: their colour, line width and redaction block size, in
/// region pixels.
pub const Style = struct {
    colour: Rgb,
    width: f32,
    block: f32,
};

/// Where region pixels land on a canvas: at `x`, `y`, times `scale`.
pub const Placement = struct {
    x: f32 = 0,
    y: f32 = 0,
    scale: f32 = 1,

    fn place(self: Placement, point: Point) Point {
        return .{ .x = self.x + point.x * self.scale, .y = self.y + point.y * self.scale };
    }
};

/// The marks of one picture, oldest first. Fixed size, so nothing to free.
pub const Annotations = struct {
    marks: [max_marks]Mark = undefined,
    mark_count: usize = 0,
    points: [max_pen_points]Point = undefined,
    point_count: usize = 0,
    /// True from `begin` until `finish`: the newest mark still follows the drag.
    drawing: bool = false,

    /// The marks so far.
    pub fn slice(self: *const Annotations) []const Mark {
        return self.marks[0..self.mark_count];
    }

    /// Starts a mark at `point`. Ignored once `max_marks` are kept.
    pub fn begin(self: *Annotations, tool: Tool, point: Point) void {
        if (self.mark_count == max_marks) return;
        self.marks[self.mark_count] = .{ .tool = tool, .start = point, .end = point, .first_point = self.point_count };
        self.mark_count += 1;
        self.drawing = true;
        if (tool == .pen) self.addPenPoint(point);
    }

    /// Moves the end of the mark being drawn to `point`.
    pub fn extend(self: *Annotations, point: Point) void {
        if (!self.drawing) return;
        const mark = &self.marks[self.mark_count - 1];
        mark.end = point;
        if (mark.tool == .pen) self.addPenPoint(point);
    }

    /// Ends the drag. A mark that covers nothing (a click without a drag)
    /// is dropped, except a pen dot.
    pub fn finish(self: *Annotations) void {
        if (!self.drawing) return;
        self.drawing = false;
        const mark = self.marks[self.mark_count - 1];
        const moved = mark.start.x != mark.end.x or mark.start.y != mark.end.y;
        if (!moved and mark.tool != .pen) self.undo();
    }

    /// Removes the newest mark.
    pub fn undo(self: *Annotations) void {
        if (self.mark_count == 0) return;
        self.mark_count -= 1;
        self.point_count = self.marks[self.mark_count].first_point;
        self.drawing = false;
    }

    /// Removes every mark.
    pub fn clear(self: *Annotations) void {
        self.* = .{};
    }

    fn addPenPoint(self: *Annotations, point: Point) void {
        if (self.point_count == max_pen_points) return;
        self.points[self.point_count] = point;
        self.point_count += 1;
        self.marks[self.mark_count - 1].point_count += 1;
    }

    /// Draws every mark on `canvas`, oldest first, so a redaction hides
    /// the marks under it too.
    pub fn draw(self: *const Annotations, canvas: Canvas, placement: Placement, style: Style) void {
        const width = style.width * placement.scale;
        for (self.slice()) |mark| {
            const start = placement.place(mark.start);
            const end = placement.place(mark.end);
            switch (mark.tool) {
                .rect => drawOutline(canvas, start, end, width, style.colour),
                .arrow => drawArrow(canvas, start, end, width, style.colour),
                .pen => self.drawStroke(canvas, mark, placement, width, style.colour),
                .redact => pixelate(canvas, start, end, @max(1, @round(style.block * placement.scale))),
            }
        }
    }

    fn drawStroke(self: *const Annotations, canvas: Canvas, mark: Mark, placement: Placement, width: f32, colour: Rgb) void {
        const stroke = self.points[mark.first_point..][0..mark.point_count];
        if (stroke.len == 0) return;
        var previous = placement.place(stroke[0]);
        lines.drawLine(canvas, previous, previous, width, colour);
        for (stroke[1..]) |point| {
            const next = placement.place(point);
            lines.drawLine(canvas, previous, next, width, colour);
            previous = next;
        }
    }
};

fn drawOutline(canvas: Canvas, start: Point, end: Point, width: f32, colour: Rgb) void {
    const top_right = Point{ .x = end.x, .y = start.y };
    const bottom_left = Point{ .x = start.x, .y = end.y };
    lines.drawLine(canvas, start, top_right, width, colour);
    lines.drawLine(canvas, top_right, end, width, colour);
    lines.drawLine(canvas, end, bottom_left, width, colour);
    lines.drawLine(canvas, bottom_left, start, width, colour);
}

fn drawArrow(canvas: Canvas, start: Point, end: Point, width: f32, colour: Rgb) void {
    lines.drawLine(canvas, start, end, width, colour);
    const angle = std.math.atan2(start.y - end.y, start.x - end.x);
    const head = width * arrow_head_widths;
    for ([_]f32{ angle - arrow_head_angle, angle + arrow_head_angle }) |side| {
        const tip = Point{ .x = end.x + head * @cos(side), .y = end.y + head * @sin(side) };
        lines.drawLine(canvas, end, tip, width, colour);
    }
}

/// Replaces each `block` x `block` square between `start` and `end` with
/// its average colour, counting blocks from the rectangle's top left.
fn pixelate(canvas: Canvas, start: Point, end: Point, block: f32) void {
    const left = canvasCoordinate(@min(start.x, end.x), canvas.width);
    const top = canvasCoordinate(@min(start.y, end.y), canvas.height);
    const right = canvasCoordinate(@max(start.x, end.x), canvas.width);
    const bottom = canvasCoordinate(@max(start.y, end.y), canvas.height);
    const step: u32 = @intFromFloat(block);
    var row = top;
    while (row < bottom) : (row += step) {
        var column = left;
        while (column < right) : (column += step) {
            const block_right = @min(column + step, right);
            const block_bottom = @min(row + step, bottom);
            fillAverage(canvas, column, row, block_right, block_bottom);
        }
    }
}

fn canvasCoordinate(value: f32, limit: u32) u32 {
    return @intFromFloat(std.math.clamp(@round(value), 0, @as(f32, @floatFromInt(limit))));
}

fn fillAverage(canvas: Canvas, left: u32, top: u32, right: u32, bottom: u32) void {
    var red: u64 = 0;
    var green: u64 = 0;
    var blue: u64 = 0;
    for (top..bottom) |row| {
        for (canvas.pixels[row * canvas.width ..][left..right]) |pixel| {
            const colour = Rgb.fromXrgb(pixel);
            red += colour.red;
            green += colour.green;
            blue += colour.blue;
        }
    }
    const count: u64 = @as(u64, right - left) * (bottom - top);
    if (count == 0) return;
    const average = Rgb{ .red = @intCast(red / count), .green = @intCast(green / count), .blue = @intCast(blue / count) };
    for (top..bottom) |row| @memset(canvas.pixels[row * canvas.width ..][left..right], average.toXrgb());
}

const testing = std.testing;
const test_style = Style{ .colour = .{ .red = 255, .green = 0, .blue = 0 }, .width = 2, .block = 4 };

test "a drag makes a mark and undo removes it with its pen points" {
    var marks = Annotations{};
    marks.begin(.pen, .{ .x = 1, .y = 1 });
    marks.extend(.{ .x = 2, .y = 2 });
    marks.finish();
    marks.begin(.rect, .{ .x = 0, .y = 0 });
    marks.extend(.{ .x = 5, .y = 5 });
    marks.finish();
    try testing.expectEqual(@as(usize, 2), marks.slice().len);
    try testing.expectEqual(@as(usize, 2), marks.point_count);
    marks.undo();
    marks.undo();
    try testing.expectEqual(@as(usize, 0), marks.slice().len);
    try testing.expectEqual(@as(usize, 0), marks.point_count);
}

test "a click without a drag leaves no rectangle" {
    var marks = Annotations{};
    marks.begin(.rect, .{ .x = 3, .y = 3 });
    marks.finish();
    try testing.expectEqual(@as(usize, 0), marks.slice().len);
}

test "a rectangle mark is drawn at its scaled place" {
    var pixels: [20 * 20]u32 = @splat(0);
    const canvas = Canvas{ .pixels = &pixels, .width = 20, .height = 20 };
    var marks = Annotations{};
    marks.begin(.rect, .{ .x = 2, .y = 2 });
    marks.extend(.{ .x = 8, .y = 8 });
    marks.finish();
    marks.draw(canvas, .{ .scale = 2 }, test_style);
    try testing.expectEqual(test_style.colour.toXrgb(), pixels[10 * 20 + 4]);
    try testing.expectEqual(@as(u32, 0), pixels[10 * 20 + 10]);
}

test "a redaction averages each block" {
    var pixels: [8 * 4]u32 = undefined;
    for (0..4) |row| {
        for (0..8) |column| pixels[row * 8 + column] = if (column % 2 == 0) 0x000000 else 0x00ff00;
    }
    const canvas = Canvas{ .pixels = &pixels, .width = 8, .height = 4 };
    var marks = Annotations{};
    marks.begin(.redact, .{ .x = 0, .y = 0 });
    marks.extend(.{ .x = 8, .y = 4 });
    marks.finish();
    marks.draw(canvas, .{}, test_style);
    for (pixels) |pixel| try testing.expectEqual(@as(u32, 0x007f00), pixel);
}
