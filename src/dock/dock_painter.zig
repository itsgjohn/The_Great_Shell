// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws the dock and its two small popups. The dock: a rounded plate in
//! `surface_container`, each item's icon (or a tile with its first letter),
//! the hovered cell lifted, and one dot per window under running apps, the
//! focused app's dots in `primary`. The tooltip: the app's name on a small
//! plate. The menu: its rows, the hovered one lifted. Buffers are
//! premultiplied ARGB, cleared to see-through, then given alpha by the
//! launcher's `applyAlpha`, so the rounded corners blend.

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const fit_text = @import("../text/fit_text.zig");
const Font = @import("../text/font.zig").Font;
const launcher_painter = @import("../launcher/launcher_painter.zig");
const dock_layout = @import("dock_layout.zig");
const dock_menu = @import("dock_menu.zig");
const schema = @import("../config/schema.zig");

const Rect = shapes.Rect;
const Layout = dock_layout.Layout;
const Size = dock_layout.Size;

/// See-through: alpha 0 around the plates.
const clear_alpha: u8 = 0;
const clear_colour = theme.Rgb{ .red = 0, .green = 0, .blue = 0 };
/// Height of the tooltip plate, space beside its text, and its widest text.
pub const tooltip_height = 28;
const tooltip_padding = 10;
const tooltip_radius = 8;
const tooltip_max_text = 240;
/// Longest tooltip text kept, in bytes.
pub const max_name_bytes = 128;

/// One item as the painter shows it.
pub const ItemView = struct {
    name: []const u8,
    /// `icon_size` squared RGBA pixels, or null for the letter tile.
    icon_pixels: ?[]const u8 = null,
    dots: usize = 0,
    focused: bool = false,
};

/// The open menu: for which item, its entries, the hovered row.
pub const MenuView = struct {
    item: usize,
    entries: dock_menu.Entries,
    row: ?usize = null,
};

/// Everything the dock shows. Slices are borrowed from the dock source.
pub const View = struct {
    edge: schema.DockEdge = .bottom,
    icon_size: u32,
    reserve: bool = false,
    auto_hide: bool = false,
    items: []const ItemView,
    hovered: ?usize = null,
    hidden: bool = false,
    tooltip: ?usize = null,
    menu: ?MenuView = null,

    /// Where the items go.
    pub fn layout(self: View) Layout {
        return .{ .edge = self.edge, .icon_size = self.icon_size, .count = self.items.len };
    }
};

/// Draws the dock with its plate moved `slide` pixels towards the screen edge.
pub fn drawDock(kit: paint_kit.Kit, canvas: Canvas, view: View, slide: i32) !void {
    const layout = view.layout();
    canvas.fill(clear_colour);
    const size = layout.surfaceSize();
    const plate = shifted(.{ .x = 0, .y = 0, .width = size.width, .height = size.height }, view.edge, slide);
    shapes.fillRoundedRect(canvas, plate, dock_layout.plate_radius, kit.palette.surface_container);
    for (view.items, 0..) |item, index| {
        try drawItem(kit, canvas, layout, index, item, view.hovered == index, slide);
    }
    launcher_painter.applyAlpha(canvas, plate, dock_layout.plate_radius, clear_alpha);
}

fn drawItem(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, index: usize, item: ItemView, hovered: bool, slide: i32) !void {
    const palette = kit.palette;
    if (hovered) shapes.fillRoundedRect(canvas, shifted(layout.cellRect(index), layout.edge, slide), dock_layout.cell_radius, palette.surface_container_highest);
    const icon = shifted(layout.iconRect(index), layout.edge, slide);
    if (item.icon_pixels) |pixels| {
        canvas.blendImage(icon.x, icon.y, pixels, icon.width, icon.height);
    } else {
        try drawLetterTile(kit, canvas, icon, item.name);
    }
    const dot_colour = if (item.focused) palette.primary else palette.on_surface_variant;
    for (0..item.dots) |dot| {
        shapes.fillCircle(canvas, shifted(layout.dotRect(index, dot, item.dots), layout.edge, slide), dot_colour);
    }
}

// An app without a picture shows its first letter on a tile.
fn drawLetterTile(kit: paint_kit.Kit, canvas: Canvas, tile: Rect, name: []const u8) !void {
    shapes.fillRoundedRect(canvas, tile, dock_layout.cell_radius, kit.palette.primary_container);
    var letter_buffer: [4]u8 = undefined;
    const letter = launcher_painter.firstLetter(name, &letter_buffer);
    const letter_width: i32 = @intCast(try kit.font.measure(letter));
    const letter_x = tile.x + @divTrunc(@as(i32, @intCast(tile.width)) - letter_width, 2);
    try kit.drawText(canvas, letter_x, tile.y, tile.height, letter, kit.palette.on_primary_container);
}

/// The tooltip plate's size for `name`.
pub fn tooltipSize(font: *Font, name: []const u8) !Size {
    const text_width = @min(try font.measure(name), tooltip_max_text);
    return .{ .width = text_width + 2 * tooltip_padding, .height = tooltip_height };
}

/// Draws the tooltip plate at `box` with `name` in it.
pub fn drawTooltip(kit: paint_kit.Kit, canvas: Canvas, box: Rect, name: []const u8) !void {
    canvas.fill(clear_colour);
    shapes.fillRoundedRect(canvas, box, tooltip_radius, kit.palette.surface_container_highest);
    var buffer: [max_name_bytes]u8 = undefined;
    const text = try fit_text.fitText(kit.font, name, box.width - 2 * tooltip_padding, &buffer);
    try kit.drawText(canvas, box.x + tooltip_padding, box.y, box.height, text, kit.palette.on_surface);
    launcher_painter.applyAlpha(canvas, box, tooltip_radius, clear_alpha);
}

/// Draws the menu box at `box` with its rows.
pub fn drawMenu(kit: paint_kit.Kit, canvas: Canvas, box: Rect, menu: MenuView) !void {
    const palette = kit.palette;
    canvas.fill(clear_colour);
    shapes.fillRoundedRect(canvas, box, dock_menu.box_radius, palette.surface_container);
    for (menu.entries.slice(), 0..) |entry, index| {
        const row = dock_menu.rowRect(box, index);
        if (menu.row == index) shapes.fillRoundedRect(canvas, row, dock_menu.row_radius, palette.surface_container_highest);
        try kit.drawText(canvas, row.x + dock_menu.text_inset, row.y, row.height, entry.label(), palette.on_surface);
    }
    launcher_painter.applyAlpha(canvas, box, dock_menu.box_radius, clear_alpha);
}

// `rect` moved `slide` pixels towards the screen edge.
fn shifted(rect: Rect, edge: schema.DockEdge, slide: i32) Rect {
    var moved = rect;
    switch (edge) {
        .bottom => moved.y += slide,
        .left => moved.x -= slide,
        .right => moved.x += slide,
    }
    return moved;
}

const testing = std.testing;

test "a slide moves towards the dock's own edge" {
    const rect = Rect{ .x = 10, .y = 10, .width = 4, .height = 4 };
    try testing.expectEqual(@as(i32, 15), shifted(rect, .bottom, 5).y);
    try testing.expectEqual(@as(i32, 5), shifted(rect, .left, 5).x);
    try testing.expectEqual(@as(i32, 15), shifted(rect, .right, 5).x);
}

test "a view lays out one cell per item" {
    const items = [_]ItemView{ .{ .name = "a" }, .{ .name = "b" } };
    const view = View{ .icon_size = 32, .items = &items };
    try testing.expectEqual(@as(usize, 2), view.layout().count);
}
