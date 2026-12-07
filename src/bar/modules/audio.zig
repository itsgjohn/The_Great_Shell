// SPDX-License-Identifier: GPL-3.0-or-later
//! The audio module: a speaker icon and the default sink's volume as text.
//! Without a sink only the off icon shows, dimmed; muted audio is dimmed
//! too. Without an icon font only the text shows.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const IconSet = @import("../../draw/icon_set.zig").IconSet;
const layout = @import("../layout.zig");
const audio_state = @import("../../audio/audio_state.zig");

const PaintContext = @import("paint_context.zig").PaintContext;

const Reading = audio_state.Reading;

/// Space between the icon and the percent.
pub const icon_gap: u32 = 4;

/// The audio module of one bar.
pub const Audio = struct {
    reading: Reading = .{},

    /// Keeps `reading` and returns true when it differs from the one shown.
    pub fn take(self: *Audio, reading: Reading) bool {
        if (std.meta.eql(reading, self.reading)) return false;
        self.reading = reading;
        return true;
    }

    /// Returns how wide the module is; 0 hides it.
    pub fn width(self: *const Audio, context: *const PaintContext) !u32 {
        const reading = self.reading;
        const icon_width = if (context.icons) |set| try set.width(reading.iconName()) else 0;
        if (!reading.available) return icon_width;
        var buffer: [audio_state.text_capacity]u8 = undefined;
        const text_width = try context.font.measure(reading.percentText(&buffer));
        if (icon_width == 0) return text_width;
        return icon_width + icon_gap + text_width;
    }

    /// Draws the module with its left edge at `x`.
    pub fn draw(self: *const Audio, context: *const PaintContext, canvas: Canvas, x: i32) !void {
        const reading = self.reading;
        const quiet = !reading.available or reading.muted;
        const colour = if (quiet) context.palette.on_surface_variant else context.palette.on_surface;
        var text_x = x;
        if (context.icons) |set| {
            const metrics = set.metrics();
            const baseline = layout.centredBaseline(context.height, metrics.ascent, metrics.descent);
            const name = reading.iconName();
            try set.draw(canvas, x, baseline, name, colour);
            text_x += @as(i32, @intCast(try set.width(name) + icon_gap));
        }
        if (!reading.available) return;
        var buffer: [audio_state.text_capacity]u8 = undefined;
        try context.font.draw(canvas, text_x, context.baseline, reading.percentText(&buffer), colour);
    }
};

test "without a sink or an icon font the module takes no room" {
    // Decided before any font is touched.
    const audio = Audio{};
    try std.testing.expectEqual(@as(u32, 0), try audio.width(&test_context));
}

test "only a different reading asks for a redraw" {
    var audio = Audio{};
    const reading = Reading{ .available = true, .percent = 30 };
    try std.testing.expect(audio.take(reading));
    try std.testing.expect(!audio.take(reading));
    try std.testing.expect(audio.take(.{ .available = true, .percent = 31 }));
}

// A context whose font is never touched, for modules decided before drawing.
const test_context = PaintContext{ .font = undefined, .icons = null, .palette = &theme.Palette{}, .height = 30, .baseline = 20 };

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
