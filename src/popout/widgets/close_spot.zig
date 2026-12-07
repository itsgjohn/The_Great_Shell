// SPDX-License-Identifier: GPL-3.0-or-later
//! A small round close button with a cross: the close spot at the end of a
//! popout's header row and on each notification card.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const paint_kit = @import("paint_kit.zig");

/// Side of the square spot in pixels.
pub const side = 24;
/// The icon drawn in the spot.
const close_icon = "close";

/// Draws the spot with its top left corner at `x`, `top`. Without an icon
/// font only the circle shows.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, x: i32, top: i32) !void {
    const spot = area(x, top);
    shapes.fillCircle(canvas, spot, kit.palette.surface_container_high);
    const icons = kit.icons orelse return;
    const icon_left = spot.x + @divTrunc(@as(i32, side) - @as(i32, @intCast(try icons.width(close_icon))), 2);
    _ = try paint_kit.Kit.drawIcon(canvas, kit.icons, icon_left, spot.y, side, close_icon, kit.palette.on_surface_variant);
}

/// The square a spot drawn at `x`, `top` covers.
pub fn area(x: i32, top: i32) shapes.Rect {
    return .{ .x = x, .y = top, .width = side, .height = side };
}

/// True when `px`, `py` is on a spot drawn at `x`, `top`.
pub fn hits(x: i32, top: i32, px: f64, py: f64) bool {
    return paint_kit.rectContains(area(x, top), px, py);
}

test "the spot is filled and takes clicks inside its square" {
    var pixels: [side * side]u32 = @splat(0);
    const canvas = Canvas{ .pixels = &pixels, .width = side, .height = side };
    const palette = @import("../../theme.zig").Palette{};
    const kit = paint_kit.Kit{ .font = undefined, .icons = null, .big_icons = null, .palette = &palette };
    try draw(kit, canvas, 0, 0);
    try std.testing.expectEqual(palette.surface_container_high.toXrgb(), pixels[(side / 2) * side + side / 2]);
    try std.testing.expect(hits(0, 0, 1, 1));
    try std.testing.expect(!hits(0, 0, side, 1));
}
