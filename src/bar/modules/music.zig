// SPDX-License-Identifier: GPL-3.0-or-later
//! The music module: a note icon and "title - artist" of the chosen MPRIS
//! player, shortened with "…" to `label_max_width`. Hidden while no player
//! is on the bus; dimmed while the player is not playing.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const Font = @import("../../text/font.zig").Font;
const fit_text = @import("../../text/fit_text.zig");
const layout = @import("../layout.zig");
const music_state = @import("../../music/music_state.zig");

const PaintContext = @import("paint_context.zig").PaintContext;

const Reading = music_state.Reading;

/// Widest the label is ever drawn, in pixels.
pub const label_max_width = 240;
/// Space between the icon and the label.
pub const icon_gap: u32 = 4;
/// The icon in front of the label.
const icon_name = "music_note";

/// Room for the fitted label.
const Label = struct {
    buffer: [fit_text.buffer_capacity]u8 = undefined,
    joined: [music_state.label_capacity]u8 = undefined,

    // The label shortened to `label_max_width`; lives in this struct.
    fn fitted(self: *Label, font: *Font, reading: *const Reading) ![]const u8 {
        const text = reading.labelText(&self.joined);
        if (text.len == 0) return "";
        return fit_text.fitText(font, text, label_max_width, &self.buffer);
    }
};

/// The music module of one bar.
pub const Music = struct {
    reading: Reading = .{},

    /// Keeps `reading` and returns true when it differs from the one shown.
    pub fn take(self: *Music, reading: Reading) bool {
        if (std.meta.eql(reading, self.reading)) return false;
        self.reading = reading;
        return true;
    }

    /// Returns how wide the module is; 0 hides it.
    pub fn width(self: *const Music, context: *const PaintContext) !u32 {
        if (!self.reading.available) return 0;
        const icon_width = if (context.icons) |set| try set.width(icon_name) else 0;
        var label = Label{};
        const text = try label.fitted(context.font, &self.reading);
        if (text.len == 0) return icon_width;
        const text_width = try context.font.measure(text);
        if (icon_width == 0) return text_width;
        return icon_width + icon_gap + text_width;
    }

    /// Draws the module with its left edge at `x`.
    pub fn draw(self: *const Music, context: *const PaintContext, canvas: Canvas, x: i32) !void {
        if (!self.reading.available) return;
        const palette = context.palette;
        const colour = if (self.reading.status == .playing) palette.on_surface else palette.on_surface_variant;
        var text_x = x;
        if (context.icons) |set| {
            const metrics = set.metrics();
            const baseline = layout.centredBaseline(context.height, metrics.ascent, metrics.descent);
            try set.draw(canvas, x, baseline, icon_name, colour);
            const icon_width = try set.width(icon_name);
            if (icon_width != 0) text_x += @as(i32, @intCast(icon_width + icon_gap));
        }
        var label = Label{};
        const text = try label.fitted(context.font, &self.reading);
        if (text.len == 0) return;
        try context.font.draw(canvas, text_x, context.baseline, text, colour);
    }
};

test "without a player the module takes no room" {
    // Decided before any font is touched.
    const music = Music{};
    try std.testing.expectEqual(@as(u32, 0), try music.width(&test_context));
}

test "only a different reading asks for a redraw" {
    var music = Music{};
    const reading = Reading{ .available = true, .title = music_state.Text.of("Song") };
    try std.testing.expect(!music.take(.{}));
    try std.testing.expect(music.take(reading));
    try std.testing.expect(!music.take(reading));
}

// A context whose font is never touched, for modules decided before drawing.
const test_context = PaintContext{ .font = undefined, .icons = null, .palette = &theme.Palette{}, .height = 30, .baseline = 20 };

const font_face = @import("../../text/font_face.zig");
const defaults = @import("../../text/defaults.zig");
const test_pixel_size = 14;

test "a long label is held to the maximum width" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const font = try Font.open(std.testing.allocator, library, defaults.ui_font_family, test_pixel_size);
    defer font.close();
    const long: [music_state.text_capacity]u8 = @splat('W');
    const reading = Reading{ .available = true, .title = music_state.Text.of(&long), .artist = music_state.Text.of("Band") };
    const context = PaintContext{ .font = font, .icons = null, .palette = &theme.Palette{}, .height = 30, .baseline = 20 };
    const music = Music{ .reading = reading };
    const module_width = try music.width(&context);
    try std.testing.expect(module_width > 0 and module_width <= label_max_width);
    const short = Reading{ .available = true, .title = music_state.Text.of("Song") };
    const short_music = Music{ .reading = short };
    try std.testing.expectEqual(try font.measure("Song"), try short_music.width(&context));
}
