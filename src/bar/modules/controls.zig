// SPDX-License-Identifier: GPL-3.0-or-later
//! The controls module: one icon that opens and closes the control centre
//! when clicked. Without an icon font it shows a short word instead, so the
//! button never disappears.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const layout = @import("../layout.zig");
const PaintContext = @import("paint_context.zig").PaintContext;

/// The icon font ligature drawn on the bar.
pub const icon_name = "tune";
/// What is drawn instead when there is no icon font.
pub const fallback_text = "Controls";

/// Returns how wide the module is.
pub fn width(context: *const PaintContext) !u32 {
    const set = context.icons orelse return context.font.measure(fallback_text);
    return set.width(icon_name);
}

/// Draws the module with its left edge at `x`: the icon centred on the bar,
/// or the word on the text baseline.
pub fn draw(context: *const PaintContext, canvas: Canvas, x: i32) !void {
    const palette = context.palette;
    const set = context.icons orelse return context.font.draw(canvas, x, context.baseline, fallback_text, palette.on_surface);
    const metrics = set.metrics();
    const baseline = layout.centredBaseline(context.height, metrics.ascent, metrics.descent);
    try set.draw(canvas, x, baseline, icon_name, palette.on_surface);
}

/// True when `x` (surface pixels) lies on the module drawn from `left`,
/// `module_width` wide.
pub fn hits(left: i32, module_width: u32, x: f64) bool {
    const start: f64 = @floatFromInt(left);
    return x >= start and x < start + @as(f64, @floatFromInt(module_width));
}

test "a click inside the module hits it, one beside it does not" {
    try std.testing.expect(hits(100, 20, 100));
    try std.testing.expect(hits(100, 20, 119.5));
    try std.testing.expect(!hits(100, 20, 120));
    try std.testing.expect(!hits(100, 20, 99));
}
