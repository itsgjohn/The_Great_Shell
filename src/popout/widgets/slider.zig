// SPDX-License-Identifier: GPL-3.0-or-later
//! A horizontal slider for a percent, such as the volume: a thin track, its
//! filled part in the primary colour and a round handle. A click or drag
//! sets the value where the pointer is; a scroll steps it.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const paint_kit = @import("paint_kit.zig");

/// Height of the slider row in pixels; the handle fills it.
pub const height = 20;
/// Thickness of the track.
const track_thickness = 6;
/// The highest value.
pub const max_percent: u8 = 100;
/// How far one scroll step moves the value.
pub const scroll_step_percent: u8 = 5;

/// Draws the slider across `width` pixels from `x`, `top`, filled to
/// `percent`.
pub fn draw(canvas: Canvas, palette: *const theme.Palette, x: i32, top: i32, width: u32, percent: u8) void {
    const track_top = top + (height - track_thickness) / 2;
    const track = shapes.Rect{ .x = x, .y = track_top, .width = width, .height = track_thickness };
    shapes.fillRoundedRect(canvas, track, track_thickness / 2, palette.surface_container_highest);
    const handle_x = handleCentre(x, width, percent);
    const filled = shapes.Rect{ .x = x, .y = track_top, .width = @intCast(handle_x - x), .height = track_thickness };
    shapes.fillRoundedRect(canvas, filled, track_thickness / 2, palette.primary);
    const handle = shapes.Rect{ .x = handle_x - height / 2, .y = top, .width = height, .height = height };
    shapes.fillCircle(canvas, handle, palette.primary);
}

/// The percent the column `px` stands for on a slider at `x`, `width`;
/// columns past either end give 0 or 100.
pub fn percentAt(x: i32, width: u32, px: f64) u8 {
    const travel = travelWidth(width);
    if (travel == 0) return 0;
    const offset = px - @as(f64, @floatFromInt(x + height / 2));
    const fraction = std.math.clamp(offset / @as(f64, @floatFromInt(travel)), 0, 1);
    return @intFromFloat(@round(fraction * max_percent));
}

/// The value after a scroll of `amount` (positive is down, which lowers it).
pub fn stepped(percent: u8, amount: f64) u8 {
    if (amount > 0) return percent -| scroll_step_percent;
    if (amount < 0) return @min(percent +| scroll_step_percent, max_percent);
    return percent;
}

/// True when `px`, `py` is on a slider at `x`, `top`, `width`.
pub fn hits(x: i32, top: i32, width: u32, px: f64, py: f64) bool {
    return paint_kit.rectContains(.{ .x = x, .y = top, .width = width, .height = height }, px, py);
}

// The handle's centre travels between half a handle from either end.
fn travelWidth(width: u32) u32 {
    return width -| height;
}

fn handleCentre(x: i32, width: u32, percent: u8) i32 {
    const travel: u32 = travelWidth(width);
    const along = travel * @min(percent, max_percent) / max_percent;
    return x + height / 2 + @as(i32, @intCast(along));
}

test "a column maps to a percent and back" {
    const x = 10;
    const width = 220;
    try std.testing.expectEqual(@as(u8, 0), percentAt(x, width, 0));
    try std.testing.expectEqual(@as(u8, 100), percentAt(x, width, 1000));
    try std.testing.expectEqual(@as(u8, 50), percentAt(x, width, @floatFromInt(handleCentre(x, width, 50))));
}

test "a scroll steps the value and stays in range" {
    try std.testing.expectEqual(@as(u8, 45), stepped(50, 15));
    try std.testing.expectEqual(@as(u8, 55), stepped(50, -15));
    try std.testing.expectEqual(@as(u8, 0), stepped(3, 15));
    try std.testing.expectEqual(@as(u8, 100), stepped(98, -15));
}

test "the filled part follows the value" {
    const width = 120;
    var pixels: [width * height]u32 = @splat(0);
    const canvas = Canvas{ .pixels = &pixels, .width = width, .height = height };
    const palette = theme.Palette{};
    draw(canvas, &palette, 0, 0, width, 100);
    try std.testing.expectEqual(palette.primary.toXrgb(), pixels[(height / 2) * width + width / 2]);
    try std.testing.expect(hits(0, 0, width, 5, 5));
}
