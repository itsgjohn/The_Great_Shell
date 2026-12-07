// SPDX-License-Identifier: GPL-3.0-or-later
//! A round button with an icon in the middle, such as play or next. The
//! main button of a row is filled with the primary colour, the others with
//! a raised surface colour.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const theme = @import("../../theme.zig");
const paint_kit = @import("paint_kit.zig");

/// Side of the button in pixels.
pub const side = 40;

/// How the button looks.
pub const Style = enum { main, plain };

/// Draws the button with its top left corner at `x`, `top`. Without an icon
/// font only the circle shows.
/// `hover` (0 to 1) is how lit the button is.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, x: i32, top: i32, icon: []const u8, style: Style, hover: f32) !void {
    const base = if (style == .main) kit.palette.primary else kit.palette.surface_container_highest;
    const fill = paint_kit.lifted(base, kit.palette.on_surface, hover);
    const ink = if (style == .main) kit.palette.on_primary else kit.palette.on_surface;
    shapes.fillCircle(canvas, area(x, top), fill);
    const icons = kit.icons orelse return;
    const icon_width: i32 = @intCast(try icons.width(icon));
    const icon_x = x + @divTrunc(side - icon_width, 2);
    _ = try paint_kit.Kit.drawIcon(canvas, icons, icon_x, top, side, icon, ink);
}

/// The square a button drawn at `x`, `top` covers.
pub fn area(x: i32, top: i32) shapes.Rect {
    return .{ .x = x, .y = top, .width = side, .height = side };
}

/// True when `px`, `py` is on a button drawn at `x`, `top`.
pub fn hits(x: i32, top: i32, px: f64, py: f64) bool {
    return paint_kit.rectContains(area(x, top), px, py);
}

test "the main button is filled with the primary colour" {
    var pixels: [side * side]u32 = @splat(0);
    const canvas = Canvas{ .pixels = &pixels, .width = side, .height = side };
    const palette = theme.Palette{};
    const kit = paint_kit.Kit{ .font = undefined, .icons = null, .big_icons = null, .palette = &palette };
    try draw(kit, canvas, 0, 0, "play_arrow", .main, 0);
    try std.testing.expectEqual(palette.primary.toXrgb(), pixels[(side / 2) * side + side / 2]);
    try draw(kit, canvas, 0, 0, "skip_next", .plain, 0);
    try std.testing.expectEqual(palette.surface_container_highest.toXrgb(), pixels[(side / 2) * side + side / 2]);
    try std.testing.expect(hits(0, 0, 1, 20));
    try std.testing.expect(!hits(0, 0, side, 20));
}
