// SPDX-License-Identifier: GPL-3.0-or-later
//! An on/off switch: a pill-shaped track with a round knob, on the right
//! and in the primary colour when on.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const paint_kit = @import("paint_kit.zig");

/// Size of the switch in pixels.
pub const width = 40;
pub const height = 22;
/// Space between the knob and the track's edge.
const knob_inset = 3;

/// Draws the switch with its top left corner at `x`, `top`.
pub fn draw(canvas: Canvas, palette: *const theme.Palette, x: i32, top: i32, on: bool) void {
    const track = area(x, top);
    shapes.fillRoundedRect(canvas, track, height / 2, if (on) palette.primary else palette.surface_container_highest);
    const knob_side = height - 2 * knob_inset;
    const knob_x = if (on) x + width - knob_inset - knob_side else x + knob_inset;
    const knob = shapes.Rect{ .x = knob_x, .y = top + knob_inset, .width = knob_side, .height = knob_side };
    shapes.fillCircle(canvas, knob, if (on) palette.on_primary else palette.on_surface_variant);
}

/// The rectangle a switch drawn at `x`, `top` covers.
pub fn area(x: i32, top: i32) shapes.Rect {
    return .{ .x = x, .y = top, .width = width, .height = height };
}

/// True when `px`, `py` is on a switch drawn at `x`, `top`.
pub fn hits(x: i32, top: i32, px: f64, py: f64) bool {
    return paint_kit.rectContains(area(x, top), px, py);
}

test "the knob moves to the right and takes the primary track when on" {
    var pixels: [width * height]u32 = @splat(0);
    const canvas = Canvas{ .pixels = &pixels, .width = width, .height = height };
    const palette = theme.Palette{};
    draw(canvas, &palette, 0, 0, true);
    const right_knob = pixels[(height / 2) * width + width - height / 2];
    try std.testing.expectEqual(palette.on_primary.toXrgb(), right_knob);
    try std.testing.expectEqual(palette.primary.toXrgb(), pixels[(height / 2) * width + height / 2 - knob_inset - 1]);
    try std.testing.expect(hits(0, 0, 1, 1));
    try std.testing.expect(!hits(0, 0, width, 1));
}
