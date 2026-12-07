// SPDX-License-Identifier: GPL-3.0-or-later
//! A clickable row of a list, such as a device or an access point: an icon,
//! a text and a trailing state on the right. The selected row is lifted
//! with a lighter background.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const paint_kit = @import("paint_kit.zig");
const fit_text = @import("../../text/fit_text.zig");

/// Height of the row in pixels.
pub const height = 32;
/// Space inside the row's background on the left and right.
const inner_padding = 8;
/// Corner radius of the row's background.
const corner_radius = 8;

/// What one row shows.
pub const Row = struct {
    icon: []const u8,
    text: []const u8,
    /// Shown dim at the right end; empty for none.
    trailing: []const u8 = "",
    /// An icon at the right end, left of `trailing`; empty for none.
    trailing_icon: []const u8 = "",
    /// Drawn lifted and in the primary colour, such as the active device.
    selected: bool = false,
    /// How lit the hover highlight is, from 0 to 1.
    hover: f32 = 0,
};

/// Draws `row` across `width` pixels from `x`, `top`.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, x: i32, top: i32, width: u32, row: Row) !void {
    const palette = kit.palette;
    const background = if (row.selected)
        palette.surface_container_highest
    else
        paint_kit.lifted(palette.surface_container_high, palette.surface_container_highest, row.hover);
    shapes.fillRoundedRect(canvas, area(x, top, width), corner_radius, background);
    const text_colour = if (row.selected) palette.primary else palette.on_surface;
    const icon_x = x + inner_padding;
    const icon_width = try paint_kit.Kit.drawIcon(canvas, kit.icons, icon_x, top, height, row.icon, text_colour);
    const text_x = if (icon_width == 0) icon_x else icon_x + @as(i32, @intCast(icon_width + paint_kit.icon_gap));
    const right = x + @as(i32, @intCast(width)) - inner_padding;
    const trailing_width: i32 = if (row.trailing.len == 0) 0 else @intCast(try kit.font.measure(row.trailing) + paint_kit.icon_gap);
    const trailing_icon_width = try drawTrailingIcon(kit, canvas, right - trailing_width, top, row.trailing_icon);
    // The text stops short of the trailing state, however long it is.
    const room = right - trailing_width - trailing_icon_width - text_x;
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const fitted = try fit_text.fitText(kit.font, row.text, @intCast(@max(room, 0)), &buffer);
    try kit.drawText(canvas, text_x, top, height, fitted, text_colour);
    if (row.trailing.len == 0) return;
    try kit.drawTextRight(canvas, right, top, height, row.trailing, palette.on_surface_variant);
}

// Draws the icon ending at `right` and returns the room it took, with a gap.
fn drawTrailingIcon(kit: paint_kit.Kit, canvas: Canvas, right: i32, top: i32, name: []const u8) !i32 {
    const icons = kit.icons orelse return 0;
    if (name.len == 0) return 0;
    const icon_width: i32 = @intCast(try icons.width(name));
    if (icon_width == 0) return 0;
    _ = try paint_kit.Kit.drawIcon(canvas, icons, right - icon_width, top, height, name, kit.palette.on_surface_variant);
    return icon_width + paint_kit.icon_gap;
}

/// The rectangle a row drawn at `x`, `top`, `width` covers.
pub fn area(x: i32, top: i32, width: u32) shapes.Rect {
    return .{ .x = x, .y = top, .width = width, .height = height };
}

/// Which row of a list starting at `top` (rows `height + gap` apart) is
/// under `py`, or null between rows and past `count`.
pub fn indexAt(top: i32, gap: u32, count: usize, x: i32, width: u32, px: f64, py: f64) ?usize {
    const pitch = height + gap;
    for (0..count) |index| {
        const row_top = top + @as(i32, @intCast(index * pitch));
        if (paint_kit.rectContains(area(x, row_top, width), px, py)) return index;
    }
    return null;
}

test "a point finds its row and misses the gaps" {
    const gap = 4;
    try std.testing.expectEqual(@as(?usize, 0), indexAt(100, gap, 3, 0, 50, 10, 101));
    try std.testing.expectEqual(@as(?usize, 1), indexAt(100, gap, 3, 0, 50, 10, 100 + height + gap + 1));
    try std.testing.expectEqual(@as(?usize, null), indexAt(100, gap, 3, 0, 50, 10, 100 + height + 1));
    try std.testing.expectEqual(@as(?usize, null), indexAt(100, gap, 1, 0, 50, 10, 100 + height + gap + 1));
}
