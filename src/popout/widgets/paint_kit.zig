// SPDX-License-Identifier: GPL-3.0-or-later
//! What every popout widget draws with (fonts, icons, colours) and the few
//! measures they share, so the widgets line up in every card.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const Font = @import("../../text/font.zig").Font;
const IconSet = @import("../../draw/icon_set.zig").IconSet;
const font_face = @import("../../text/font_face.zig");

/// Space between the card's edge and its content.
pub const card_padding = 16;
/// Space between two rows of a card.
pub const row_gap = 6;
/// Space between an icon and the text beside it.
pub const icon_gap = 8;

/// The item of the card the pointer is over and how lit it is right now.
pub const Hover = struct {
    item: ?u8 = null,
    amount: f32 = 0,

    /// How lit the item at `index` is, from 0 to 1.
    pub fn of(self: Hover, index: usize) f32 {
        const lit_item = self.item orelse return 0;
        if (lit_item != index) return 0;
        return self.amount;
    }
};

/// How far a hovered item's colour moves towards its highlight colour, out
/// of 255, when fully lit.
pub const hover_strength: u8 = 48;

/// Moves `base` towards `highlight` by `lit` (0 to 1) of the hover strength.
pub fn lifted(base: theme.Rgb, highlight: theme.Rgb, lit: f32) theme.Rgb {
    const strength: f32 = @floatFromInt(hover_strength);
    return base.mix(highlight, @intFromFloat(@round(strength * std.math.clamp(lit, 0, 1))));
}

/// The tools a widget draws with. All borrowed; the popout owns none of them
/// except `big_icons`, which it opens while it is shown.
pub const Kit = struct {
    font: *Font,
    /// Icons at the bar's size; null when the icon font is missing.
    icons: ?IconSet,
    /// Large icons for a card's main picture; null when not open.
    big_icons: ?IconSet,
    palette: *const theme.Palette,
    /// The hovered item, for rows and buttons that light up.
    hover: Hover = .{},
    /// The slider position to show while it glides; null shows the reading.
    slider_percent: ?u8 = null,

    /// Draws `text` in `colour` with its left edge at `x`, centred in the
    /// row from `top` that is `height` pixels high.
    pub fn drawText(self: Kit, canvas: Canvas, x: i32, top: i32, height: u32, text: []const u8, colour: theme.Rgb) !void {
        try self.font.draw(canvas, x, top + centredBaseline(self.font.metrics(), height), text, colour);
    }

    /// Draws `text` so that it ends at `right`, centred like `drawText`.
    pub fn drawTextRight(self: Kit, canvas: Canvas, right: i32, top: i32, height: u32, text: []const u8, colour: theme.Rgb) !void {
        const width: i32 = @intCast(try self.font.measure(text));
        try self.drawText(canvas, right - width, top, height, text, colour);
    }

    /// Draws the icon `name` from `set` with its left edge at `x`, centred in
    /// the row from `top`. Returns its width, or 0 without an icon font.
    pub fn drawIcon(canvas: Canvas, set: ?IconSet, x: i32, top: i32, height: u32, name: []const u8, colour: theme.Rgb) !u32 {
        const icons = set orelse return 0;
        try icons.draw(canvas, x, top + centredBaseline(icons.metrics(), height), name, colour);
        return icons.width(name);
    }
};

/// The baseline that centres a line of text in a row `height` pixels high,
/// counted from the row's top.
pub fn centredBaseline(metrics: font_face.Metrics, height: u32) i32 {
    return @divTrunc(@as(i32, @intCast(height)) + metrics.ascent - metrics.descent, 2);
}

/// True when the point `x`, `y` lies inside `rect`.
pub fn rectContains(rect: shapes.Rect, x: f64, y: f64) bool {
    const left: f64 = @floatFromInt(rect.x);
    const top: f64 = @floatFromInt(rect.y);
    return x >= left and y >= top and
        x < left + @as(f64, @floatFromInt(rect.width)) and
        y < top + @as(f64, @floatFromInt(rect.height));
}

test "only the hovered item is lit, and a lit colour moves towards the highlight" {
    const hover = Hover{ .item = 1, .amount = 0.5 };
    try std.testing.expectEqual(@as(f32, 0.5), hover.of(1));
    try std.testing.expectEqual(@as(f32, 0), hover.of(0));
    const palette = theme.Palette{};
    try std.testing.expectEqual(palette.surface, lifted(palette.surface, palette.primary, 0));
    try std.testing.expect(!std.meta.eql(palette.surface, lifted(palette.surface, palette.primary, 1)));
}

test "a rectangle holds the points on its top and left edges only" {
    const rect = shapes.Rect{ .x = 10, .y = 20, .width = 5, .height = 5 };
    try std.testing.expect(rectContains(rect, 10, 20));
    try std.testing.expect(rectContains(rect, 14.9, 24.9));
    try std.testing.expect(!rectContains(rect, 15, 22));
    try std.testing.expect(!rectContains(rect, 12, 19.9));
}

test "the baseline centres the text box in the row" {
    const metrics = font_face.Metrics{ .ascent = 10, .descent = 4, .line_height = 16 };
    try std.testing.expectEqual(@as(i32, 21), centredBaseline(metrics, 36));
}
