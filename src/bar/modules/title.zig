// SPDX-License-Identifier: GPL-3.0-or-later
//! The title module: the focused window title of the bar's own monitor,
//! shortened with "…" when it is too wide.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const Font = @import("../../text/font.zig").Font;
const fit_text = @import("../../text/fit_text.zig");
const mango_state = @import("../../mango/mango_state.zig");
const PaintContext = @import("paint_context.zig").PaintContext;

/// Widest the title is ever drawn, in pixels, however much room there is.
pub const title_max_width = 480;
/// Size of the buffer `fit` writes a shortened title into.
pub const buffer_capacity = fit_text.buffer_capacity;

/// The title module of one bar: the focused window's title on its monitor.
/// Its width depends on the room the other modules leave, so the painter
/// fits the text with `fit` and measures the result itself.
pub const Title = struct {
    text: mango_state.Title = .{},

    /// Keeps `text` and returns true when it differs from the one shown.
    pub fn take(self: *Title, text: mango_state.Title) bool {
        if (std.meta.eql(text, self.text)) return false;
        self.text = text;
        return true;
    }

    /// Draws `fitted` (from `fit`) with its left edge at `x`.
    pub fn draw(self: *const Title, context: *const PaintContext, canvas: Canvas, x: i32, fitted: []const u8) !void {
        _ = self;
        try context.font.draw(canvas, x, context.baseline, fitted, context.palette.on_surface);
    }
};

/// Returns the text to show for `title` in at most `room` pixels (and never
/// more than `title_max_width`). Returns "" when the title is empty or not
/// even "…" fits, so the module takes no space. The result is `title` itself
/// or lives in `buffer`, which the caller owns.
pub fn fit(font: *Font, title: []const u8, room: u32, buffer: *[buffer_capacity]u8) ![]const u8 {
    if (title.len == 0) return "";
    const max_width = @min(room, title_max_width);
    const fitted = try fit_text.fitText(font, title, max_width, buffer);
    if (try font.measure(fitted) > max_width) return "";
    return fitted;
}

const font_face = @import("../../text/font_face.zig");
const defaults = @import("../../text/defaults.zig");
const test_pixel_size = 14;

test "an empty title takes no space" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const font = try Font.open(std.testing.allocator, library, defaults.ui_font_family, test_pixel_size);
    defer font.close();
    var buffer: [buffer_capacity]u8 = undefined;
    try std.testing.expectEqualStrings("", try fit(font, "", 1000, &buffer));
    try std.testing.expectEqualStrings("", try fit(font, "Hello", 0, &buffer));
}

test "a long title stays within the maximum width" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const font = try Font.open(std.testing.allocator, library, defaults.ui_font_family, test_pixel_size);
    defer font.close();
    var buffer: [buffer_capacity]u8 = undefined;
    const long: [200]u8 = @splat('W');
    const fitted = try fit(font, &long, 10_000, &buffer);
    try std.testing.expect(fitted.len > 0);
    try std.testing.expect(try font.measure(fitted) <= title_max_width);
    try std.testing.expectEqualStrings("Hello", try fit(font, "Hello", 10_000, &buffer));
}

test "only a different title asks for a redraw" {
    var title = Title{};
    try std.testing.expect(!title.take(.{}));
    try std.testing.expect(title.take(mango_state.Title.of("Hello")));
    try std.testing.expect(!title.take(mango_state.Title.of("Hello")));
}
