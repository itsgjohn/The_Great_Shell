// SPDX-License-Identifier: GPL-3.0-or-later
//! The clock module: the local time as `HH:MM` or `HH:MM:SS`. The text comes
//! from the event loop's clock timer; this file keeps a copy per bar and
//! draws it.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const Font = @import("../../text/font.zig").Font;
const local_time = @import("../../clock/local_time.zig");
const FixedText = @import("../../mango/mango_state.zig").FixedText;

/// The clock text a bar shows; empty until the first tick arrives.
pub const ClockText = FixedText(local_time.buffer_capacity);

/// Draws `text` with its left edge at `x` on `baseline`.
pub fn draw(font: *Font, canvas: Canvas, x: i32, baseline: i32, text: []const u8, palette: *const theme.Palette) !void {
    try font.draw(canvas, x, baseline, text, palette.on_surface);
}

test "clock texts compare by content" {
    const a = ClockText.of("12:34");
    const b = ClockText.of("12:34");
    try std.testing.expect(std.meta.eql(a, b));
    try std.testing.expect(!std.meta.eql(a, ClockText.of("12:35")));
}
