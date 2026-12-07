// SPDX-License-Identifier: GPL-3.0-or-later
//! A row of a card with a dim label on the left and its value on the right,
//! such as "State  Discharging".

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const paint_kit = @import("paint_kit.zig");

/// Height of the row in pixels.
pub const height = 22;

/// Draws the row across `width` pixels from `x`, `top`.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, x: i32, top: i32, width: u32, label: []const u8, value: []const u8) !void {
    try kit.drawText(canvas, x, top, height, label, kit.palette.on_surface_variant);
    try kit.drawTextRight(canvas, x + @as(i32, @intCast(width)), top, height, value, kit.palette.on_surface);
}

// Drawing needs a font, so this only makes sure that the code compiles; the
// popout check looks at the pixels.
test {
    std.testing.refAllDecls(@This());
}
