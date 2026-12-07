// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws one notification card onto a canvas exactly its size (see
//! `card_layout.zig` for where things go): background, icon, app name and
//! time, close spot, summary, body lines and action buttons. The rounded
//! corners are cut by the caller, after any fade.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const card_widget = @import("../popout/widgets/card.zig");
const close_spot = @import("../popout/widgets/close_spot.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const fit_text = @import("../text/fit_text.zig");
const wrap_text = @import("../text/wrap_text.zig");
const local_time = @import("../clock/local_time.zig");
const layout = @import("card_layout.zig");
const popup_icon = @import("popup_icon.zig");
const Card = @import("popup_view.zig").Card;

/// The icon drawn when the notification has no picture of its own.
const fallback_icon = "notifications";
/// Corner radius of the icon's fallback square and of the buttons.
const small_radius = 8;
/// Space between the app name and the time.
const time_gap = 8;

/// How many body lines `card` takes at the card's text width.
pub fn bodyLineCount(kit: paint_kit.Kit, card: *const Card) !usize {
    var lines = wrap_text.Lines{};
    try wrap_text.wrap(kit.font, card.body.slice(), layout.text_width, layout.max_body_lines, &lines);
    return lines.count;
}

/// Draws `card` with `shape` onto `canvas`, which is the card's size.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, card: *const Card, shape: layout.Shape) !void {
    card_widget.drawBackground(canvas, kit.palette);
    try drawIcon(kit, canvas, card);
    try drawHeader(kit, canvas, card);
    try drawSummary(kit, canvas, card.summary.slice());
    try drawBody(kit, canvas, card.body.slice());
    for (card.buttonSlice(), 0..) |button, index| {
        try drawButton(kit, canvas, shape.button(index), button.label.slice());
    }
}

fn drawIcon(kit: paint_kit.Kit, canvas: Canvas, card: *const Card) !void {
    const area = layout.iconArea();
    if (card.has_icon) {
        canvas.blendImage(area.x, area.y, &card.icon, popup_icon.icon_side, popup_icon.icon_side);
        return;
    }
    shapes.fillRoundedRect(canvas, area, small_radius, kit.palette.surface_container_highest);
    const icons = kit.icons orelse return;
    const icon_width: i32 = @intCast(try icons.width(fallback_icon));
    const icon_x = area.x + @divTrunc(@as(i32, popup_icon.icon_side) - icon_width, 2);
    _ = try paint_kit.Kit.drawIcon(canvas, icons, icon_x, area.y, popup_icon.icon_side, fallback_icon, kit.palette.primary);
}

// The app name on the left, the arrival time after it and the close spot
// at the right end.
fn drawHeader(kit: paint_kit.Kit, canvas: Canvas, card: *const Card) !void {
    const close_x = layout.closeSpotX();
    try close_spot.draw(kit, canvas, close_x, layout.padding);
    var time_buffer: [local_time.buffer_capacity]u8 = undefined;
    // A time that cannot be formatted is left out rather than failing the card.
    const time = local_time.format(card.received_unix_s, &time_buffer, false) catch "";
    const time_right = close_x - time_gap;
    try kit.drawTextRight(canvas, time_right, layout.padding, layout.header_height, time, kit.palette.on_surface_variant);
    const time_width: i32 = @intCast(try kit.font.measure(time));
    const name_room = time_right - time_width - time_gap - layout.text_x;
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const name = try fit_text.fitText(kit.font, card.app_name.slice(), @intCast(@max(name_room, 0)), &buffer);
    try kit.drawText(canvas, layout.text_x, layout.padding, layout.header_height, name, kit.palette.on_surface_variant);
}

// The summary is drawn twice, one pixel apart, so it stands out as bold
// next to the body: the shell opens only one weight of its font.
fn drawSummary(kit: paint_kit.Kit, canvas: Canvas, summary: []const u8) !void {
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const fitted = try fit_text.fitText(kit.font, summary, layout.text_width - 1, &buffer);
    try kit.drawText(canvas, layout.text_x, layout.summary_top, layout.line_height, fitted, kit.palette.on_surface);
    try kit.drawText(canvas, layout.text_x + 1, layout.summary_top, layout.line_height, fitted, kit.palette.on_surface);
}

fn drawBody(kit: paint_kit.Kit, canvas: Canvas, body: []const u8) !void {
    var lines = wrap_text.Lines{};
    try wrap_text.wrap(kit.font, body, layout.text_width, layout.max_body_lines, &lines);
    for (lines.slice(), 0..) |line, index| {
        const top: i32 = @intCast(layout.body_top + index * layout.line_height);
        try kit.drawText(canvas, layout.text_x, top, layout.line_height, line, kit.palette.on_surface_variant);
    }
}

fn drawButton(kit: paint_kit.Kit, canvas: Canvas, area: shapes.Rect, label: []const u8) !void {
    shapes.fillRoundedRect(canvas, area, small_radius, kit.palette.primary);
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const fitted = try fit_text.fitText(kit.font, label, area.width -| 2 * small_radius, &buffer);
    const label_width: i32 = @intCast(try kit.font.measure(fitted));
    const label_x = area.x + @divTrunc(@as(i32, @intCast(area.width)) - label_width, 2);
    try kit.drawText(canvas, label_x, area.y, area.height, fitted, kit.palette.on_primary);
}

// Drawing needs a font, so this only makes sure that the code compiles; the
// notification check looks at the pixels.
test {
    std.testing.refAllDecls(@This());
}
