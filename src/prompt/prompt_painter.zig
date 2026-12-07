// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws the prompt card onto its full-screen surface: a dimmed backdrop, the
//! card with a lock icon, the title, the message lines, a field of dots per
//! password, an optional checkbox, an error line and the Cancel and OK
//! buttons. Colours come from the theme. Long lines are cut with an
//! ellipsis so they stay inside the card.

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const launcher_painter = @import("../launcher/launcher_painter.zig");
const Font = @import("../text/font.zig").Font;
const prompt_layout = @import("prompt_layout.zig");
const prompt_state = @import("prompt_state.zig");

const Layout = prompt_layout.Layout;
const Rect = shapes.Rect;

const card_radius = 20;
const field_radius = 24;
const button_radius = 16;
const field_border = 2;
const checkbox_size = 20;
const checkbox_radius = 5;
const checkbox_gap = 10;
const dot_size = 10;
const dot_step = 18;
/// Dots beyond this many are not drawn, so they never leave the field.
const max_dots = 18;
const lock_icon = "lock";
const ellipsis = "…";
/// Longest text a row is shaped from, before it is cut to fit.
const fit_capacity = 256;
const default_ok_text = "OK";
const default_cancel_text = "Cancel";

/// Everything the card shows. The texts are borrowed.
pub const View = struct {
    title: []const u8 = "",
    message: []const u8 = "",
    detail: []const u8 = "",
    error_text: []const u8 = "",
    kind: prompt_state.Kind = .password,
    dot_counts: [prompt_layout.max_fields]usize = @splat(0),
    focus: usize = 0,
    /// Text of the checkbox; empty means none.
    choice_label: []const u8 = "",
    choice_on: bool = false,
    /// Button texts; empty ones fall back to "OK" and "Cancel".
    ok_label: []const u8 = "",
    cancel_label: []const u8 = "",

    /// The card's shape, for the layout.
    pub fn shape(self: View) prompt_layout.Shape {
        return .{ .field_count = self.kind.fieldCount(), .has_choice = self.choice_label.len > 0 };
    }
};

/// Draws `view` placed by `layout`, alpha included.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: View) !void {
    const palette = kit.palette;
    const backdrop = launcher_painter.backdrop_alpha;
    canvas.fill(launcher_painter.premultiplied(palette.scrim, backdrop));
    shapes.fillRoundedRect(canvas, layout.card, card_radius, palette.surface_container);
    try drawIcon(kit, canvas, layout.icon);
    try drawCentred(kit, canvas, layout.title, view.title, palette.on_surface);
    try drawCentred(kit, canvas, layout.message, view.message, palette.on_surface_variant);
    try drawCentred(kit, canvas, layout.detail, view.detail, palette.on_surface_variant);
    for (0..layout.field_count) |index| drawField(canvas, layout.fields[index], view, index, palette);
    if (layout.has_choice) try drawChoice(kit, canvas, layout.choice, view);
    try drawCentred(kit, canvas, layout.error_line, view.error_text, palette.@"error");
    try drawButton(kit, canvas, layout.cancel, textOr(view.cancel_label, default_cancel_text), false);
    try drawButton(kit, canvas, layout.ok, textOr(view.ok_label, default_ok_text), true);
    launcher_painter.applyAlpha(canvas, layout.card, card_radius, backdrop);
}

fn textOr(text: []const u8, fallback: []const u8) []const u8 {
    return if (text.len > 0) text else fallback;
}

// The accent circle with the lock icon; the circle alone without an icon font.
fn drawIcon(kit: paint_kit.Kit, canvas: Canvas, area: Rect) !void {
    const palette = kit.palette;
    shapes.fillCircle(canvas, area, palette.primary);
    const icons = kit.icons orelse return;
    const width: i32 = @intCast(try icons.width(lock_icon));
    const x = area.x + @divTrunc(@as(i32, @intCast(area.width)) - width, 2);
    _ = try paint_kit.Kit.drawIcon(canvas, icons, x, area.y, area.height, lock_icon, palette.on_primary);
}

// A field with a border that shows the focus (or an error), and one dot per
// typed character.
fn drawField(canvas: Canvas, area: Rect, view: View, index: usize, palette: *const theme.Palette) void {
    const focused = index == view.focus and view.kind.fieldCount() > 1;
    const border = if (view.error_text.len > 0) palette.@"error" else if (focused) palette.primary else palette.surface_container_highest;
    shapes.fillRoundedRect(canvas, area, field_radius, border);
    shapes.fillRoundedRect(canvas, inset(area, field_border), field_radius, palette.surface_container_low);
    drawDots(canvas, area, view.dot_counts[index], palette.on_surface);
}

fn inset(rect: Rect, by: u32) Rect {
    return .{
        .x = rect.x + @as(i32, @intCast(by)),
        .y = rect.y + @as(i32, @intCast(by)),
        .width = rect.width - 2 * by,
        .height = rect.height - 2 * by,
    };
}

fn drawDots(canvas: Canvas, field: Rect, count: usize, ink: theme.Rgb) void {
    const shown: u32 = @intCast(@min(count, max_dots));
    if (shown == 0) return;
    const row_width = shown * dot_step - (dot_step - dot_size);
    var x = field.x + centredOffset(field.width, row_width);
    const y = field.y + centredOffset(field.height, dot_size);
    for (0..shown) |_| {
        shapes.fillCircle(canvas, .{ .x = x, .y = y, .width = dot_size, .height = dot_size }, ink);
        x += dot_step;
    }
}

fn centredOffset(outer: u32, inner: u32) i32 {
    return @divTrunc(@as(i32, @intCast(outer)) - @as(i32, @intCast(inner)), 2);
}

fn drawChoice(kit: paint_kit.Kit, canvas: Canvas, area: Rect, view: View) !void {
    const palette = kit.palette;
    const box = Rect{ .x = area.x, .y = area.y + centredOffset(area.height, checkbox_size), .width = checkbox_size, .height = checkbox_size };
    shapes.fillRoundedRect(canvas, box, checkbox_radius, if (view.choice_on) palette.primary else palette.surface_container_highest);
    if (!view.choice_on) shapes.fillRoundedRect(canvas, inset(box, field_border), checkbox_radius, palette.surface_container_low);
    const text_x = area.x + checkbox_size + checkbox_gap;
    var buffer: [fit_capacity]u8 = undefined;
    const label = try fitted(kit.font, view.choice_label, area.width - checkbox_size - checkbox_gap, &buffer);
    try kit.drawText(canvas, text_x, area.y, area.height, label, palette.on_surface);
}

fn drawButton(kit: paint_kit.Kit, canvas: Canvas, area: Rect, text: []const u8, primary: bool) !void {
    const palette = kit.palette;
    shapes.fillRoundedRect(canvas, area, button_radius, if (primary) palette.primary else palette.surface_container_high);
    const ink = if (primary) palette.on_primary else palette.on_surface;
    try drawCentred(kit, canvas, area, text, ink);
}

// Draws `text` in the middle of `area`, cut to fit; nothing for empty text.
fn drawCentred(kit: paint_kit.Kit, canvas: Canvas, area: Rect, text: []const u8, ink: theme.Rgb) !void {
    if (text.len == 0) return;
    var buffer: [fit_capacity]u8 = undefined;
    const line = try fitted(kit.font, text, area.width, &buffer);
    const width: i32 = @intCast(try kit.font.measure(line));
    const x = area.x + centredOffset(area.width, @intCast(width));
    try kit.drawText(canvas, x, area.y, area.height, line, ink);
}

/// `text`, or its start with an ellipsis when it is wider than `max_width`.
/// The result may point into `buffer`.
pub fn fitted(font: *Font, text: []const u8, max_width: u32, buffer: *[fit_capacity]u8) ![]const u8 {
    var length = cutAtBoundary(text, fit_capacity - ellipsis.len);
    if (length == text.len and try font.measure(text) <= max_width) return text;
    while (length > 0) {
        @memcpy(buffer[0..length], text[0..length]);
        @memcpy(buffer[length..][0..ellipsis.len], ellipsis);
        const candidate = buffer[0 .. length + ellipsis.len];
        if (try font.measure(candidate) <= max_width) return candidate;
        length = cutAtBoundary(text, length - 1);
    }
    return ellipsis;
}

// The largest length up to `limit` that does not split a UTF-8 character.
fn cutAtBoundary(text: []const u8, limit: usize) usize {
    var length = @min(text.len, limit);
    while (length > 0 and length < text.len and text[length] & 0b1100_0000 == 0b1000_0000) length -= 1;
    return length;
}

test "text is cut only on character boundaries" {
    try std.testing.expectEqual(@as(usize, 3), cutAtBoundary("abc", 10));
    try std.testing.expectEqual(@as(usize, 1), cutAtBoundary("aé", 2));
    try std.testing.expectEqual(@as(usize, 3), cutAtBoundary("aé", 3));
}

test "the view's shape follows its kind and checkbox" {
    const view = View{ .kind = .new_password, .choice_label = "Remember" };
    try std.testing.expectEqual(@as(usize, 2), view.shape().field_count);
    try std.testing.expect(view.shape().has_choice);
    try std.testing.expectEqual(@as(usize, 0), (View{ .kind = .yes_no }).shape().field_count);
}
