// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws the clipboard panel onto its full-screen surface: the launcher's
//! dimmed backdrop, panel and search field, and one row per entry (a
//! thumbnail for an image, the text preview, a star and a delete control),
//! the selected row lifted. Same premultiplied-alpha scheme as the launcher.

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const fit_text = @import("../text/fit_text.zig");
const launcher_painter = @import("../launcher/launcher_painter.zig");
const picker_layout = @import("picker_layout.zig");
const thumbnails = @import("thumbnails.zig");

const Layout = picker_layout.Layout;
const Rect = shapes.Rect;

/// Corner radius of the panel and of a selected row.
const panel_radius = 16;
const row_radius = 10;
/// Space inside a row before its content.
const inner_padding = 12;
const hint_text = "Search clipboard";
const star_icon = "star";
const delete_icon = "delete";
/// Drawn where a control's icon goes when there is no icon font.
const star_fallback = "*";
const delete_fallback = "x";

/// What one row shows.
pub const RowView = struct {
    /// One line of text, or a description of an image.
    text: []const u8,
    starred: bool,
    /// `thumbnails.side` squared RGBA pixels of an image entry; null for text.
    thumbnail: ?[]const u8 = null,
};

/// Everything the panel shows. Slices are borrowed from the picker.
pub const View = struct {
    query: []const u8,
    rows: []const RowView,
    selected: usize,
    /// The panel's width.
    panel_width: u32,
};

/// Draws `view` placed by `layout`, alpha included.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: View) !void {
    const palette = kit.palette;
    canvas.fill(launcher_painter.premultiplied(palette.scrim, launcher_painter.backdrop_alpha));
    shapes.fillRoundedRect(canvas, layout.panel, panel_radius, palette.surface_container);
    try launcher_painter.drawField(kit, canvas, layout.field, view.query, hint_text);
    if (view.rows.len == 0) {
        try launcher_painter.drawEmpty(kit, canvas, layout.rowRect(0));
    } else {
        for (0..layout.visible_rows) |slot| {
            const index = layout.first_row + slot;
            try drawRow(kit, canvas, layout.rowRect(slot), view.rows[index], index == view.selected);
        }
    }
    launcher_painter.applyAlpha(canvas, layout.panel, panel_radius, launcher_painter.backdrop_alpha);
}

// Thumbnail (images only), the text cut short before the controls, then
// the star and the delete control.
fn drawRow(kit: paint_kit.Kit, canvas: Canvas, area: Rect, row: RowView, selected: bool) !void {
    const palette = kit.palette;
    if (selected) shapes.fillRoundedRect(canvas, area, row_radius, palette.surface_container_highest);
    const thumbnail_x = area.x + inner_padding;
    if (row.thumbnail) |pixels| {
        const top = area.y + @as(i32, @intCast((area.height - thumbnails.side) / 2));
        canvas.blendImage(thumbnail_x, top, pixels, thumbnails.side, thumbnails.side);
    }
    const text_x = thumbnail_x + thumbnails.side + inner_padding;
    const star = picker_layout.starRect(area);
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const room: u32 = @intCast(@max(star.x - inner_padding - text_x, 0));
    const shown = try fit_text.fitText(kit.font, row.text, room, &buffer);
    const text_colour = if (selected) palette.primary else palette.on_surface;
    try kit.drawText(canvas, text_x, area.y, area.height, shown, text_colour);
    const star_colour = if (row.starred) palette.primary else palette.on_surface_variant;
    try drawControl(kit, canvas, star, star_icon, star_fallback, star_colour);
    try drawControl(kit, canvas, picker_layout.deleteRect(area), delete_icon, delete_fallback, palette.on_surface_variant);
}

// The icon centred in `box`, or `fallback` text when there is no icon font.
fn drawControl(kit: paint_kit.Kit, canvas: Canvas, box: Rect, icon: []const u8, fallback: []const u8, colour: theme.Rgb) !void {
    const width = try paint_kit.Kit.drawIcon(canvas, kit.icons, box.x, box.y, box.height, icon, colour);
    if (width != 0) return;
    const text_width: i32 = @intCast(try kit.font.measure(fallback));
    const x = box.x + @divTrunc(@as(i32, @intCast(box.width)) - text_width, 2);
    try kit.drawText(canvas, x, box.y, box.height, fallback, colour);
}
