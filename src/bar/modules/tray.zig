// SPDX-License-Identifier: GPL-3.0-or-later
//! The tray module: one icon per visible StatusNotifierItem, left to right in
//! the order they registered, and the icon under a click. An item without a
//! usable picture gets its first letter in a small circle.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const Font = @import("../../text/font.zig").Font;
const layout = @import("../layout.zig");
const PaintContext = @import("paint_context.zig").PaintContext;
const Entry = @import("../../tray/tray_icons.zig").Entry;
const tray_service = @import("../../tray/tray_service.zig");

/// Side of one icon.
pub const icon_size: u32 = tray_service.icon_size;
/// Space between two icons.
pub const spacing: u32 = 8;
/// Distance from one icon's left edge to the next one's.
const pitch = icon_size + spacing;

/// The tray module of one bar: the icons it draws, borrowed from the tray.
pub const Tray = struct {
    /// Borrowed from the tray, which hands over new entries before it frees
    /// the old ones.
    entries: []const Entry = &.{},

    /// Keeps `entries`; always true, because icon pictures can change
    /// without the list changing.
    pub fn take(self: *Tray, entries: []const Entry) bool {
        self.entries = entries;
        return true;
    }

    /// Returns how wide the module is; 0 without icons.
    pub fn width(self: *const Tray) u32 {
        return widthOf(self.entries.len);
    }

    /// Draws the icons with the module's left edge at `x`.
    pub fn draw(self: *const Tray, context: *const PaintContext, canvas: Canvas, x: i32) !void {
        try drawEntries(canvas, x, self.entries, context.font, context.palette);
    }
};

/// Returns how wide `count` icons are side by side; 0 hides the module.
pub fn widthOf(count: usize) u32 {
    if (count == 0) return 0;
    const icons: u32 = @intCast(count);
    return icons * icon_size + (icons - 1) * spacing;
}

// Draws `entries` with the module's left edge at `x`, centred on the middle
/// row of the canvas.
fn drawEntries(canvas: Canvas, x: i32, entries: []const Entry, font: *Font, palette: *const theme.Palette) !void {
    const top: i32 = @intCast((canvas.height -| icon_size) / 2);
    for (entries, 0..) |entry, index| {
        const left = x + @as(i32, @intCast(index * pitch));
        if (entry.icon) |icon| {
            canvas.blendImage(left, top, icon.rgba, icon.size, icon.size);
        } else {
            try drawLetter(canvas, left, top, entry.letter, font, palette);
        }
    }
}

// The fallback: the letter in the pill colour on an `on_surface_variant`
// circle, so it reads like a small icon.
fn drawLetter(canvas: Canvas, left: i32, top: i32, letter: u8, font: *Font, palette: *const theme.Palette) !void {
    const circle: shapes.Rect = .{ .x = left, .y = top, .width = icon_size, .height = icon_size };
    shapes.fillCircle(canvas, circle, palette.on_surface_variant);
    const text = [1]u8{letter};
    const text_width = try font.measure(&text);
    const metrics = font.metrics();
    const text_x = left + @divTrunc(@as(i32, @intCast(icon_size)) - @as(i32, @intCast(text_width)), 2);
    const baseline = top + layout.centredBaseline(icon_size, metrics.ascent, metrics.descent);
    try font.draw(canvas, text_x, baseline, &text, palette.surface_container);
}

/// Returns the index of the icon under `x`, measured from the module's left
/// edge, or null outside the module. The gap after an icon counts as that
/// icon, so there is no dead space between them.
pub fn hitTest(x: f64, count: usize) ?usize {
    if (x < 0 or x >= @as(f64, @floatFromInt(widthOf(count)))) return null;
    const index: usize = @intFromFloat(@floor(x / @as(f64, @floatFromInt(pitch))));
    return @min(index, count - 1);
}

const testing = std.testing;

test "the width counts icons and the gaps between them" {
    try testing.expectEqual(@as(u32, 0), widthOf(0));
    try testing.expectEqual(icon_size, widthOf(1));
    try testing.expectEqual(3 * icon_size + 2 * spacing, widthOf(3));
}

test "a click finds its icon" {
    try testing.expectEqual(@as(?usize, 0), hitTest(0, 2));
    try testing.expectEqual(@as(?usize, 0), hitTest(icon_size + 1, 2));
    try testing.expectEqual(@as(?usize, 1), hitTest(pitch, 2));
    try testing.expectEqual(@as(?usize, null), hitTest(widthOf(2), 2));
    try testing.expectEqual(@as(?usize, null), hitTest(-1, 2));
    try testing.expectEqual(@as(?usize, null), hitTest(0, 0));
}

test "an icon is blended into the middle row" {
    const canvas_width = icon_size;
    const canvas_height = 36;
    var pixels: [canvas_width * canvas_height]u32 = @splat(0);
    const canvas = Canvas{ .pixels = &pixels, .width = canvas_width, .height = canvas_height };
    var rgba: [icon_size * icon_size * 4]u8 = undefined;
    for (0..icon_size * icon_size) |pixel| rgba[pixel * 4 ..][0..4].* = .{ 0xff, 0, 0, 0xff };
    const entries = [_]Entry{.{
        .service = &.{},
        .path = &.{},
        .icon = .{ .size = icon_size, .rgba = &rgba },
        .letter = 'A',
        .source_key = 0,
    }};
    // A pictured entry never touches the font.
    try drawEntries(canvas, 0, &entries, undefined, &theme.Palette{});
    const red = theme.Rgb{ .red = 0xff, .green = 0, .blue = 0 };
    try testing.expectEqual(red.toXrgb(), pixels[(canvas_height / 2) * canvas_width + icon_size / 2]);
    try testing.expectEqual(@as(u32, 0), pixels[0]);
}

test "the tray takes the entries it is given and always redraws" {
    var tray = Tray{};
    try testing.expect(tray.take(&.{}));
    try testing.expectEqual(@as(u32, 0), tray.width());
}
