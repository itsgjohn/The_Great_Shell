// SPDX-License-Identifier: GPL-3.0-or-later
//! The audio module: a speaker icon and the default sink's volume as text.
//! Without a sink only the off icon shows, dimmed; muted audio is dimmed
//! too. Without an icon font only the text shows.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const Font = @import("../../text/font.zig").Font;
const IconSet = @import("../../draw/icon_set.zig").IconSet;
const layout = @import("../layout.zig");
const audio_state = @import("../../audio/audio_state.zig");

const Reading = audio_state.Reading;

/// Space between the icon and the percent.
pub const icon_gap: u32 = 4;

/// Returns how wide the module is for `reading`; 0 hides it.
pub fn width(icons: ?IconSet, font: *Font, reading: Reading) !u32 {
    const icon_width = if (icons) |set| try set.width(reading.iconName()) else 0;
    if (!reading.available) return icon_width;
    var buffer: [audio_state.text_capacity]u8 = undefined;
    const text_width = try font.measure(reading.percentText(&buffer));
    if (icon_width == 0) return text_width;
    return icon_width + icon_gap + text_width;
}

/// Draws the module with its left edge at `x`. The text stands on
/// `text_baseline`; the icon is centred on a bar `bar_height` high.
pub fn draw(
    canvas: Canvas,
    x: i32,
    text_baseline: i32,
    bar_height: u32,
    icons: ?IconSet,
    font: *Font,
    reading: Reading,
    palette: *const theme.Palette,
) !void {
    const quiet = !reading.available or reading.muted;
    const colour = if (quiet) palette.on_surface_variant else palette.on_surface;
    var text_x = x;
    if (icons) |set| {
        const metrics = set.metrics();
        const baseline = layout.centredBaseline(bar_height, metrics.ascent, metrics.descent);
        const name = reading.iconName();
        try set.draw(canvas, x, baseline, name, colour);
        text_x += @as(i32, @intCast(try set.width(name) + icon_gap));
    }
    if (!reading.available) return;
    var buffer: [audio_state.text_capacity]u8 = undefined;
    try font.draw(canvas, text_x, text_baseline, reading.percentText(&buffer), colour);
}

test "without a sink or an icon font the module takes no room" {
    // Decided before any font is touched.
    try std.testing.expectEqual(@as(u32, 0), try width(null, undefined, .{}));
}

const font_face = @import("../../text/font_face.zig");

const test_family = "Material Icons";
const test_pixel_size = 24;
const test_side = 32;
const test_baseline = 26;

test "every audio icon is drawn" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const icons = IconSet.open(std.testing.allocator, library, test_family, test_pixel_size) catch |err| switch (err) {
        // The test font is an optional package; without it there is nothing to check.
        error.FamilyNotInstalled => return error.SkipZigTest,
        else => return err,
    };
    defer icons.close();

    const readings = [_]Reading{
        .{},
        .{ .available = true, .percent = 0 },
        .{ .available = true, .percent = 30 },
        .{ .available = true, .percent = 80 },
    };
    for (readings) |reading| {
        var pixels: [test_side * test_side]u32 = @splat(0);
        const canvas = Canvas{ .pixels = &pixels, .width = test_side, .height = test_side };
        try icons.draw(canvas, 0, test_baseline, reading.iconName(), .{ .red = 255, .green = 255, .blue = 255 });
        try std.testing.expect(std.mem.count(u32, &pixels, &.{0}) < pixels.len);
    }
}
