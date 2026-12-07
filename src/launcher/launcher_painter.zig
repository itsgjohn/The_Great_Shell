// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws the launcher onto its full-screen surface: a dimmed backdrop, the
//! panel with the search field (text and caret, or a hint when empty), and
//! the result rows (icon, name, generic name), the selected one lifted.
//! The buffer is premultiplied ARGB: shapes are drawn as opaque colours over
//! a backdrop already darkened by its alpha, then `applyAlpha` gives every
//! pixel its alpha, so the anti-aliased panel corners blend correctly.

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const fit_text = @import("../text/fit_text.zig");
const app_icons = @import("app_icons.zig");
const launcher_layout = @import("launcher_layout.zig");

const Layout = launcher_layout.Layout;
const Rect = shapes.Rect;

/// How opaque the backdrop around the panel is, out of 255: dim enough to
/// mark the launcher as modal, light enough to keep the desktop visible.
pub const backdrop_alpha: u8 = 112;
/// Corner radius of the panel, the search field and a selected row.
const panel_radius = 16;
const field_radius = 12;
const row_radius = 10;
/// Space inside the field and the rows before their content.
const inner_padding = 12;
/// Size of the text caret.
const caret_width = 2;
const caret_inset = 12;
/// Space between the typed text and the caret.
const caret_gap = 1;
const hint_text = "Search apps";
const empty_text = "No results";
/// Shown where the calculator icon goes when there is no icon font.
const calc_fallback_text = "=";
const search_icon = "search";
const calc_icon = "calculate";
const full_alpha: u32 = 0xff;
const alpha_shift = 24;
const channel_mask: u32 = 0xff;

/// What one row shows.
pub const RowView = struct {
    kind: Kind,
    /// The app's name, or `= <answer>` for the calculator.
    title: []const u8,
    /// The app's generic name (or the typed sum), drawn dim at the right.
    detail: []const u8 = "",
    /// The app's icon, `app_icons.icon_byte_count` bytes; null draws the
    /// first letter of the title instead.
    icon_pixels: ?[]const u8 = null,

    pub const Kind = enum { app, calc };
};

/// Everything the launcher shows. Slices are borrowed from the launcher.
pub const View = struct {
    query: []const u8,
    rows: []const RowView,
    selected: usize,
    /// The panel width from the config.
    panel_width: u32,
};

/// Draws `view` placed by `layout`, alpha included.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: View) !void {
    const palette = kit.palette;
    canvas.fill(premultiplied(palette.scrim, backdrop_alpha));
    shapes.fillRoundedRect(canvas, layout.panel, panel_radius, palette.surface_container);
    try drawField(kit, canvas, layout.field, view.query, hint_text);
    if (view.rows.len == 0) {
        try drawEmpty(kit, canvas, layout.rowRect(0));
    } else {
        for (0..layout.visible_rows) |slot| {
            const index = layout.first_row + slot;
            try drawRow(kit, canvas, layout.rowRect(slot), view.rows[index], index == view.selected);
        }
    }
    applyAlpha(canvas, layout.panel, panel_radius, backdrop_alpha);
}

/// The field with its search icon, then the typed text and the caret, or
/// `hint` while nothing is typed.
pub fn drawField(kit: paint_kit.Kit, canvas: Canvas, field: Rect, query: []const u8, hint: []const u8) !void {
    const palette = kit.palette;
    shapes.fillRoundedRect(canvas, field, field_radius, palette.surface_container_high);
    const icon_x = field.x + inner_padding;
    const icon_width = try paint_kit.Kit.drawIcon(canvas, kit.icons, icon_x, field.y, field.height, search_icon, palette.on_surface_variant);
    const text_x = if (icon_width == 0) icon_x else icon_x + @as(i32, @intCast(icon_width + paint_kit.icon_gap));
    const right = field.x + @as(i32, @intCast(field.width)) - inner_padding;
    if (query.len == 0) {
        try kit.drawText(canvas, text_x, field.y, field.height, hint, palette.on_surface_variant);
        drawCaret(canvas, text_x, field, palette.primary);
        return;
    }
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const room: u32 = @intCast(@max(right - text_x, 0));
    const shown = try fit_text.fitText(kit.font, query, room, &buffer);
    try kit.drawText(canvas, text_x, field.y, field.height, shown, palette.on_surface);
    const text_width: i32 = @intCast(try kit.font.measure(shown));
    drawCaret(canvas, @min(text_x + text_width + caret_gap, right), field, palette.primary);
}

fn drawCaret(canvas: Canvas, x: i32, field: Rect, colour: theme.Rgb) void {
    const caret = Rect{ .x = x, .y = field.y + caret_inset, .width = caret_width, .height = field.height - 2 * caret_inset };
    shapes.fillRect(canvas, caret, colour);
}

/// The "No results" line centred in `area`.
pub fn drawEmpty(kit: paint_kit.Kit, canvas: Canvas, area: Rect) !void {
    const width: i32 = @intCast(try kit.font.measure(empty_text));
    const x = area.x + @divTrunc(@as(i32, @intCast(area.width)) - width, 2);
    try kit.drawText(canvas, x, area.y, area.height, empty_text, kit.palette.on_surface_variant);
}

// Icon, title, and the detail ending at the right edge; the title is cut
// short so it never runs into the detail.
fn drawRow(kit: paint_kit.Kit, canvas: Canvas, area: Rect, row: RowView, selected: bool) !void {
    const palette = kit.palette;
    if (selected) shapes.fillRoundedRect(canvas, area, row_radius, palette.surface_container_highest);
    const icon_x = area.x + inner_padding;
    const icon_top = area.y + @as(i32, @intCast((area.height - app_icons.icon_side) / 2));
    switch (row.kind) {
        .app => try drawAppIcon(kit, canvas, icon_x, icon_top, row),
        .calc => try drawCalcIcon(kit, canvas, icon_x, area),
    }
    const text_x = icon_x + app_icons.icon_side + inner_padding;
    const right = area.x + @as(i32, @intCast(area.width)) - inner_padding;
    var detail_width: i32 = 0;
    if (row.detail.len > 0) {
        detail_width = @intCast(try kit.font.measure(row.detail) + paint_kit.icon_gap);
        try kit.drawTextRight(canvas, right, area.y, area.height, row.detail, palette.on_surface_variant);
    }
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const room: u32 = @intCast(@max(right - detail_width - text_x, 0));
    const title = try fit_text.fitText(kit.font, row.title, room, &buffer);
    const title_colour = if (selected) palette.primary else palette.on_surface;
    try kit.drawText(canvas, text_x, area.y, area.height, title, title_colour);
}

// The app's picture, or a tile with its first letter.
fn drawAppIcon(kit: paint_kit.Kit, canvas: Canvas, x: i32, top: i32, row: RowView) !void {
    if (row.icon_pixels) |pixels| {
        canvas.blendImage(x, top, pixels, app_icons.icon_side, app_icons.icon_side);
        return;
    }
    const palette = kit.palette;
    const tile = Rect{ .x = x, .y = top, .width = app_icons.icon_side, .height = app_icons.icon_side };
    shapes.fillRoundedRect(canvas, tile, row_radius, palette.primary_container);
    var letter_buffer: [4]u8 = undefined;
    const letter = firstLetter(row.title, &letter_buffer);
    const letter_width: i32 = @intCast(try kit.font.measure(letter));
    const letter_x = x + @divTrunc(@as(i32, app_icons.icon_side) - letter_width, 2);
    try kit.drawText(canvas, letter_x, top, app_icons.icon_side, letter, palette.on_primary_container);
}

fn drawCalcIcon(kit: paint_kit.Kit, canvas: Canvas, x: i32, area: Rect) !void {
    const width = try paint_kit.Kit.drawIcon(canvas, kit.icons, x, area.y, area.height, calc_icon, kit.palette.primary);
    if (width == 0) try kit.drawText(canvas, x, area.y, area.height, calc_fallback_text, kit.palette.primary);
}

/// The first character of `title`, upper-cased when it is ASCII, copied
/// into `buffer`.
pub fn firstLetter(title: []const u8, buffer: *[4]u8) []const u8 {
    if (title.len == 0) return buffer[0..0];
    const length = std.unicode.utf8ByteSequenceLength(title[0]) catch 1;
    const kept = @min(length, title.len);
    @memcpy(buffer[0..kept], title[0..kept]);
    buffer[0] = std.ascii.toUpper(buffer[0]);
    return buffer[0..kept];
}

/// `colour` at `alpha`, premultiplied as the compositor expects (alpha not
/// yet set; `applyAlpha` sets it).
pub fn premultiplied(colour: theme.Rgb, alpha: u8) theme.Rgb {
    return .{
        .red = scaleChannel(colour.red, alpha),
        .green = scaleChannel(colour.green, alpha),
        .blue = scaleChannel(colour.blue, alpha),
    };
}

fn scaleChannel(value: u8, alpha: u8) u8 {
    return @intCast(@as(u32, value) * alpha / channel_mask);
}

/// Gives every pixel its alpha: `backdrop` outside the panel, opaque inside
/// it, and in between along the panel's rounded corners.
pub fn applyAlpha(canvas: Canvas, panel: Rect, radius: u32, backdrop: u8) void {
    const backdrop_bits = @as(u32, backdrop) << alpha_shift;
    for (canvas.pixels) |*pixel| pixel.* |= backdrop_bits;
    const corner = @min(radius, @min(panel.width, panel.height) / 2);
    for (0..panel.height) |row_index| {
        const row: u32 = @intCast(row_index);
        const y = panel.y + @as(i32, @intCast(row));
        for (0..panel.width) |column_index| {
            const column: u32 = @intCast(column_index);
            const coverage = panelCoverage(panel, corner, column, row);
            setAlpha(canvas, panel.x + @as(i32, @intCast(column)), y, alphaOver(backdrop, coverage));
        }
    }
}

// How much of the pixel at `column`, `row` of the panel the panel covers.
fn panelCoverage(panel: Rect, corner: u32, column: u32, row: u32) u8 {
    const near_column = @min(column, panel.width - 1 - column);
    const near_row = @min(row, panel.height - 1 - row);
    if (near_column >= corner or near_row >= corner) return 0xff;
    return shapes.cornerCoverage(panel.width, panel.height, corner, near_column, near_row);
}

// The alpha of the panel at `coverage` over the backdrop.
fn alphaOver(backdrop: u8, coverage: u8) u8 {
    const covered = @as(u32, coverage);
    return @intCast(covered + @as(u32, backdrop) * (channel_mask - covered) / channel_mask);
}

fn setAlpha(canvas: Canvas, x: i32, y: i32, alpha: u8) void {
    if (x < 0 or y < 0) return;
    const column: u32 = @intCast(x);
    const row: u32 = @intCast(y);
    if (column >= canvas.width or row >= canvas.height) return;
    const pixel = &canvas.pixels[@as(usize, row) * canvas.width + column];
    pixel.* = (pixel.* & ~(channel_mask << alpha_shift)) | (@as(u32, alpha) << alpha_shift);
}

const testing = std.testing;

test "the first letter is upper-cased and keeps whole characters" {
    var buffer: [4]u8 = undefined;
    try testing.expectEqualStrings("F", firstLetter("firefox", &buffer));
    try testing.expectEqualStrings("\u{e9}", firstLetter("\u{e9}cran", &buffer));
    try testing.expectEqualStrings("", firstLetter("", &buffer));
}

test "the backdrop is see-through, the panel opaque" {
    const side = 40;
    var pixels: [side * side]u32 = @splat(0);
    const canvas = Canvas{ .pixels = &pixels, .width = side, .height = side };
    const panel = Rect{ .x = 10, .y = 10, .width = 20, .height = 20 };
    applyAlpha(canvas, panel, 4, backdrop_alpha);
    try testing.expectEqual(@as(u32, backdrop_alpha), pixels[0] >> alpha_shift);
    try testing.expectEqual(full_alpha, pixels[20 * side + 20] >> alpha_shift);
    // The panel's very corner pixel is mostly backdrop.
    const corner_alpha = pixels[10 * side + 10] >> alpha_shift;
    try testing.expect(corner_alpha < full_alpha and corner_alpha >= backdrop_alpha);
}

test "premultiplying scales each channel by the alpha" {
    const white = theme.Rgb{ .red = 255, .green = 255, .blue = 255 };
    const dimmed = premultiplied(white, 51);
    try testing.expectEqual(@as(u8, 51), dimmed.red);
}
