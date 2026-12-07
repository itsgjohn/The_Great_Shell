// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws the overview onto its full-screen surface: a dimmed backdrop, the
//! panel, and the nine tag cells with their number and window boxes (app
//! icon centred, title below). The active tag is outlined in `primary`, an
//! urgent tag's number is drawn in `error`, empty tags are dimmed (or left
//! blank with `show_empty = false`). Colours come from the theme; the alpha
//! is set like the launcher's (`launcher_painter.applyAlpha`).

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const fit_text = @import("../text/fit_text.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const launcher_painter = @import("../launcher/launcher_painter.zig");
const app_icons = @import("../launcher/app_icons.zig");
const overview_contents = @import("overview_contents.zig");
const overview_layout = @import("overview_layout.zig");

const Layout = overview_layout.Layout;
const Contents = overview_contents.Contents;
const Rect = shapes.Rect;
const Rgb = theme.Rgb;

const panel_radius = 20;
const cell_radius = 12;
const window_radius = 6;
/// Width of the active tag's outline and the selected window's border.
const outline_width = 2;
/// Space between a window's icon and its title.
const title_gap = 2;
/// Space kept between a window's title and the box's sides.
const title_inset = 4;

/// Everything the overview shows.
pub const View = struct {
    contents: *const Contents,
    /// Each client's icon pixels (`app_icons.icon_side` square), by client
    /// list index; shorter than the list or null means a letter tile.
    icons: []const ?[]const u8,
    selected_cell: usize,
    selected_window: ?usize,
    columns: u32,
    show_empty: bool,
};

/// Draws `view` placed by `layout`, alpha included.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: View) !void {
    const palette = kit.palette;
    const backdrop = launcher_painter.backdrop_alpha;
    canvas.fill(launcher_painter.premultiplied(palette.scrim, backdrop));
    shapes.fillRoundedRect(canvas, layout.panel, panel_radius, palette.surface_container);
    for (0..overview_contents.tag_count) |cell| try drawCell(kit, canvas, layout, view, cell);
    launcher_painter.applyAlpha(canvas, layout.panel, panel_radius, backdrop);
}

fn drawCell(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: View, cell: usize) !void {
    const palette = kit.palette;
    const contents = view.contents;
    const empty = contents.cells[cell].count == 0;
    const active = contents.isActive(cell);
    const selected = cell == view.selected_cell;
    if (empty and !view.show_empty and !active and !selected) return;
    const area = layout.cells[cell];
    const fill = if (selected) palette.surface_container_highest else if (empty) palette.surface_container_low else palette.surface_container_high;
    if (active) {
        shapes.fillRoundedRect(canvas, area, cell_radius, palette.primary);
        shapes.fillRoundedRect(canvas, inset(area, outline_width), cell_radius - outline_width, fill);
    } else {
        shapes.fillRoundedRect(canvas, area, cell_radius, fill);
    }
    try drawTagNumber(kit, canvas, layout.headerOf(cell), cell, numberColour(palette, contents, cell, active, empty));
    for (0..contents.cells[cell].count) |position| {
        const is_selected = selected and view.selected_window == position;
        try drawWindow(kit, canvas, layout, view, cell, position, is_selected);
    }
}

fn numberColour(palette: *const theme.Palette, contents: *const Contents, cell: usize, active: bool, empty: bool) Rgb {
    if (contents.isUrgent(cell)) return palette.@"error";
    if (active) return palette.primary;
    if (empty) return palette.outline;
    return palette.on_surface_variant;
}

fn drawTagNumber(kit: paint_kit.Kit, canvas: Canvas, header: Rect, cell: usize, colour: Rgb) !void {
    var number_buffer: [4]u8 = undefined;
    const number = try std.fmt.bufPrint(&number_buffer, "{d}", .{cell + 1});
    try kit.drawText(canvas, header.x, header.y, header.height, number, colour);
}

// A rounded box with the app's icon in the middle and the title under it
// when there is room. The selected window gets a `primary` border.
fn drawWindow(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: View, cell: usize, position: usize, selected: bool) !void {
    const palette = kit.palette;
    const box = layout.windowRect(view.contents, cell, position);
    const client = view.contents.windowAt(cell, position);
    const fill = if (selected) palette.primary_container else palette.secondary_container;
    const border_colour = if (selected) palette.primary else palette.outline_variant;
    shapes.fillRoundedRect(canvas, box, window_radius, border_colour);
    const border: u32 = if (selected) outline_width else 1;
    if (box.width > 2 * border and box.height > 2 * border) {
        shapes.fillRoundedRect(canvas, inset(box, border), window_radius -| border, fill);
    }
    const side = app_icons.icon_side;
    if (box.width < side or box.height < side) return;
    const line_height = kit.font.metrics().ascent + kit.font.metrics().descent;
    const text_height: u32 = @intCast(@max(line_height, 0));
    const has_title_room = box.height >= side + title_gap + text_height and client.title.slice().len > 0;
    const stack_height = if (has_title_room) side + title_gap + text_height else side;
    const icon_x = box.x + @as(i32, @intCast((box.width - side) / 2));
    const icon_y = box.y + @as(i32, @intCast((box.height - stack_height) / 2));
    try drawIcon(kit, canvas, icon_x, icon_y, iconOf(view, cell, position), client.title.slice());
    if (!has_title_room) return;
    const title_top = icon_y + @as(i32, side + title_gap);
    const room = box.width -| 2 * title_inset;
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const title = try fit_text.fitText(kit.font, client.title.slice(), room, &buffer);
    const width: i32 = @intCast(try kit.font.measure(title));
    const title_x = box.x + @divTrunc(@as(i32, @intCast(box.width)) - width, 2);
    const ink = if (selected) palette.on_primary_container else palette.on_secondary_container;
    try kit.drawText(canvas, title_x, title_top, text_height, title, ink);
}

fn iconOf(view: View, cell: usize, position: usize) ?[]const u8 {
    const index = view.contents.cells[cell].indexes[position];
    if (index >= view.icons.len) return null;
    return view.icons[index];
}

// The app's picture, or a tile with the title's first letter.
fn drawIcon(kit: paint_kit.Kit, canvas: Canvas, x: i32, y: i32, pixels: ?[]const u8, title: []const u8) !void {
    const side = app_icons.icon_side;
    if (pixels) |rgba| return canvas.blendImage(x, y, rgba, side, side);
    const tile = Rect{ .x = x, .y = y, .width = side, .height = side };
    shapes.fillRoundedRect(canvas, tile, window_radius, kit.palette.primary);
    var letter_buffer: [4]u8 = undefined;
    const letter = launcher_painter.firstLetter(title, &letter_buffer);
    const letter_width: i32 = @intCast(try kit.font.measure(letter));
    try kit.drawText(canvas, x + @divTrunc(@as(i32, side) - letter_width, 2), y, side, letter, kit.palette.on_primary);
}

fn inset(rect: Rect, amount: u32) Rect {
    const shift: i32 = @intCast(amount);
    return .{ .x = rect.x + shift, .y = rect.y + shift, .width = rect.width -| 2 * amount, .height = rect.height -| 2 * amount };
}
