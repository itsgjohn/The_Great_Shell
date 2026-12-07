// SPDX-License-Identifier: GPL-3.0-or-later
//! The clock module: the local time as `HH:MM` or `HH:MM:SS`. The text comes
//! from the event loop's clock timer; each bar keeps its own `Clock`, which
//! decides when a new text needs a redraw, and measures and draws it.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const local_time = @import("../../clock/local_time.zig");
const FixedText = @import("../../mango/mango_state.zig").FixedText;
const PaintContext = @import("paint_context.zig").PaintContext;

/// The clock text a bar shows; empty until the first tick arrives.
pub const ClockText = FixedText(local_time.buffer_capacity);

/// The clock module of one bar.
pub const Clock = struct {
    text: ClockText = .{},

    /// Keeps `text` and returns true when it differs from the one shown,
    /// so a tick that changes nothing visible causes no repaint.
    pub fn take(self: *Clock, text: []const u8) bool {
        const new_text = ClockText.of(text);
        if (std.meta.eql(new_text, self.text)) return false;
        self.text = new_text;
        return true;
    }

    /// Width in pixels; 0 before the first tick, so the module takes no room.
    pub fn width(self: *const Clock, context: *const PaintContext) !u32 {
        const text = self.text.slice();
        if (text.len == 0) return 0;
        return context.font.measure(text);
    }

    /// Draws the time with its left edge at `x`.
    pub fn draw(self: *const Clock, context: *const PaintContext, canvas: Canvas, x: i32) !void {
        try context.font.draw(canvas, x, context.baseline, self.text.slice(), context.palette.on_surface);
    }
};

test "only a different text asks for a redraw" {
    var clock = Clock{};
    try std.testing.expect(clock.take("12:34"));
    try std.testing.expect(!clock.take("12:34"));
    try std.testing.expect(clock.take("12:35"));
    try std.testing.expectEqualStrings("12:35", clock.text.slice());
}

const theme = @import("../../theme.zig");
const Font = @import("../../text/font.zig").Font;
const font_face = @import("../../text/font_face.zig");
const defaults = @import("../../text/defaults.zig");
const test_pixel_size = 14;
const test_bar_height = 30;
const test_baseline = 20;

test "the clock is as wide as its text, and takes no room before a tick" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const font = try Font.open(std.testing.allocator, library, defaults.ui_font_family, test_pixel_size);
    defer font.close();
    const palette = theme.Palette{};
    const context = PaintContext{ .font = font, .icons = null, .palette = &palette, .height = test_bar_height, .baseline = test_baseline };
    var clock = Clock{};
    try std.testing.expectEqual(@as(u32, 0), try clock.width(&context));
    _ = clock.take("12:34");
    try std.testing.expectEqual(try font.measure("12:34"), try clock.width(&context));
}
