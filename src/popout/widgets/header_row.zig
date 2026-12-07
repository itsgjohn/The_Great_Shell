// SPDX-License-Identifier: GPL-3.0-or-later
//! The first row of a card: an icon and a title on the left and, at the
//! right end, a close spot that shuts the popout when clicked.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const close_spot = @import("close_spot.zig");
const paint_kit = @import("paint_kit.zig");
const fit_text = @import("../../text/fit_text.zig");

/// Height of the row in pixels.
pub const height = 28;
/// Side of the square close spot at the right end.
pub const close_side = close_spot.side;

/// Draws the row across `width` pixels from `x`, `top`.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, x: i32, top: i32, width: u32, icon: []const u8, title: []const u8) !void {
    const icon_width = try paint_kit.Kit.drawIcon(canvas, kit.icons, x, top, height, icon, kit.palette.primary);
    const title_x = if (icon_width == 0) x else x + @as(i32, @intCast(icon_width + paint_kit.icon_gap));
    // The title stops short of the close spot, however long it is.
    const used = (title_x - x) + close_side + paint_kit.icon_gap;
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const fitted = try fit_text.fitText(kit.font, title, width -| @as(u32, @intCast(used)), &buffer);
    try kit.drawText(canvas, title_x, top, height, fitted, kit.palette.on_surface);

    const spot = closeSpot(x, top, width);
    try close_spot.draw(kit, canvas, spot.x, spot.y);
}

/// Where the close spot of a row drawn at `x`, `top`, `width` lies.
pub fn closeSpot(x: i32, top: i32, width: u32) shapes.Rect {
    return close_spot.area(x + @as(i32, @intCast(width)) - close_side, top + (height - close_side) / 2);
}

/// True when `px`, `py` is on the close spot of a row at `x`, `top`, `width`.
pub fn hitsClose(x: i32, top: i32, width: u32, px: f64, py: f64) bool {
    return paint_kit.rectContains(closeSpot(x, top, width), px, py);
}

test "the close spot sits at the right end of the row" {
    const spot = closeSpot(16, 12, 200);
    try std.testing.expectEqual(@as(i32, 16 + 200 - close_side), spot.x);
    try std.testing.expect(hitsClose(16, 12, 200, 210, 24));
    try std.testing.expect(!hitsClose(16, 12, 200, 30, 24));
}
