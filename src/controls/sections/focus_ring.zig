// SPDX-License-Identifier: GPL-3.0-or-later
//! The mark of the control that has the keyboard focus: a ring a few pixels
//! outside it, drawn before the control so the control covers the middle.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");

const Rect = shapes.Rect;

/// How far the ring reaches past the control.
pub const ring_width = 3;

/// The area `control` grows to with the ring around it.
pub fn grown(control: Rect) Rect {
    return .{
        .x = control.x - ring_width,
        .y = control.y - ring_width,
        .width = control.width + 2 * ring_width,
        .height = control.height + 2 * ring_width,
    };
}

/// Draws the ring around a round control in `control`.
pub fn drawAroundCircle(canvas: Canvas, control: Rect, colour: theme.Rgb) void {
    shapes.fillCircle(canvas, grown(control), colour);
}

/// Draws the ring around a rounded rectangle control with corner `radius`.
pub fn drawAroundRect(canvas: Canvas, control: Rect, radius: u32, colour: theme.Rgb) void {
    shapes.fillRoundedRect(canvas, grown(control), radius + ring_width, colour);
}

test "the ring grows the control on every side" {
    const ring = grown(.{ .x = 10, .y = 20, .width = 40, .height = 40 });
    try std.testing.expectEqual(Rect{ .x = 10 - ring_width, .y = 20 - ring_width, .width = 40 + 2 * ring_width, .height = 40 + 2 * ring_width }, ring);
}
