// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws the round face of the analog desktop clock: a disc, twelve ticks,
//! the hour and minute hands in the chosen colour and, when asked, a second
//! hand in the accent colour. Sizes are fractions of the face's radius.

const std = @import("std");
const Rgb = @import("../theme.zig").Rgb;
const Canvas = @import("../draw/canvas.zig").Canvas;
const lines = @import("../draw/lines.zig");
const Parts = @import("../clock/local_time.zig").Parts;

const Point = lines.Point;

/// The face is this many times the main glyph size across, so that
/// `size` means a similar visual weight on every face.
const diameter_per_size = 2;
/// Free pixels around the disc, so its soft edge is not cut off.
const edge_padding = 2;

const ticks = 12;
const hours_on_face = 12;
const minutes_on_face = 60;
const seconds_on_face = 60;
const full_turn_degrees = 360.0;
const degrees_per_tick = full_turn_degrees / ticks;

const tick_inner = 0.86;
const tick_outer = 0.95;
const hour_hand_length = 0.5;
const minute_hand_length = 0.78;
const second_hand_length = 0.86;
const hub_radius_fraction = 0.06;
/// Hand widths as a fraction of the radius, never below `min_stroke` pixels.
const tick_width = 0.03;
const hour_hand_width = 0.07;
const minute_hand_width = 0.045;
const second_hand_width = 0.02;
const min_stroke = 1.5;

/// The colours of the face.
pub const Colours = struct {
    /// The round plate.
    disc: Rgb,
    /// The ticks.
    tick: Rgb,
    /// The hour and minute hands and the hub.
    hands: Rgb,
    /// The second hand.
    accent: Rgb,
};

/// The width and height of the face in pixels for main glyph size `size`.
pub fn faceSize(size: u32) u32 {
    return size * diameter_per_size + 2 * edge_padding;
}

/// Draws the face for `parts` filling the top `faceSize(size)` square of
/// `canvas`. The second hand is drawn only when `with_seconds`.
pub fn paint(canvas: Canvas, size: u32, parts: Parts, with_seconds: bool, colours: Colours) void {
    const radius: f32 = @floatFromInt(size);
    const centre = Point{ .x = radius + edge_padding, .y = radius + edge_padding };
    lines.fillDisc(canvas, centre, radius, colours.disc);
    paintTicks(canvas, centre, radius, colours.tick);

    const hour_turns = (@as(f32, @floatFromInt(parts.hour % hours_on_face)) + @as(f32, @floatFromInt(parts.minute)) / minutes_on_face) / hours_on_face;
    const minute_turns = (@as(f32, @floatFromInt(parts.minute)) + secondsFraction(parts, with_seconds)) / minutes_on_face;
    paintHand(canvas, centre, radius, hour_turns, hour_hand_length, hour_hand_width, colours.hands);
    paintHand(canvas, centre, radius, minute_turns, minute_hand_length, minute_hand_width, colours.hands);
    if (with_seconds) {
        const second_turns = @as(f32, @floatFromInt(parts.second)) / seconds_on_face;
        paintHand(canvas, centre, radius, second_turns, second_hand_length, second_hand_width, colours.accent);
    }
    lines.fillDisc(canvas, centre, radius * hub_radius_fraction, colours.hands);
}

// The part of a minute already gone, in minutes; the minute hand creeps
// only when the face shows seconds, as it would on a ticking clock.
fn secondsFraction(parts: Parts, with_seconds: bool) f32 {
    if (!with_seconds) return 0;
    return @as(f32, @floatFromInt(parts.second)) / seconds_on_face;
}

fn paintTicks(canvas: Canvas, centre: Point, radius: f32, colour: Rgb) void {
    for (0..ticks) |index| {
        const turns = @as(f32, @floatFromInt(index)) * degrees_per_tick / full_turn_degrees;
        const from = pointAt(centre, turns, radius * tick_inner);
        const to = pointAt(centre, turns, radius * tick_outer);
        lines.drawLine(canvas, from, to, stroke(radius, tick_width), colour);
    }
}

fn paintHand(canvas: Canvas, centre: Point, radius: f32, turns: f32, length: f32, width: f32, colour: Rgb) void {
    lines.drawLine(canvas, centre, pointAt(centre, turns, radius * length), stroke(radius, width), colour);
}

fn stroke(radius: f32, fraction: f32) f32 {
    return @max(radius * fraction, min_stroke);
}

// The point `distance` from `centre` at `turns` of a full turn clockwise
// from twelve o'clock.
fn pointAt(centre: Point, turns: f32, distance: f32) Point {
    const angle = turns * 2 * std.math.pi;
    return .{ .x = centre.x + @sin(angle) * distance, .y = centre.y - @cos(angle) * distance };
}

const test_size = 50;
const black: Rgb = .{ .red = 0, .green = 0, .blue = 0 };
const ink: Rgb = .{ .red = 255, .green = 255, .blue = 255 };
const plate: Rgb = .{ .red = 0, .green = 0, .blue = 200 };
const tick_colour: Rgb = .{ .red = 120, .green = 120, .blue = 120 };
const accent: Rgb = .{ .red = 255, .green = 0, .blue = 0 };
const test_colours = Colours{ .disc = plate, .tick = tick_colour, .hands = ink, .accent = accent };

fn pixelAt(canvas: Canvas, x: u32, y: u32) u32 {
    return canvas.pixels[y * canvas.width + x];
}

test "at three o'clock the hour hand points right and the minute hand up" {
    const side = faceSize(test_size);
    const pixels = try std.testing.allocator.alloc(u32, side * side);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, black.toXrgb());
    const canvas = Canvas{ .pixels = pixels, .width = side, .height = side };
    paint(canvas, test_size, .{ .hour = 3, .minute = 0, .second = 0 }, false, test_colours);

    const middle = side / 2;
    // On the hour hand, right of the hub, and on the minute hand, above it.
    try std.testing.expectEqual(ink.toXrgb(), pixelAt(canvas, middle + 15, middle));
    try std.testing.expectEqual(ink.toXrgb(), pixelAt(canvas, middle, middle - 30));
    // Between the hands the plate shows; the hour hand does not point down.
    try std.testing.expectEqual(plate.toXrgb(), pixelAt(canvas, middle - 20, middle + 20));
    try std.testing.expectEqual(plate.toXrgb(), pixelAt(canvas, middle, middle + 15));
    // The corner of the square is outside the disc.
    try std.testing.expectEqual(black.toXrgb(), pixelAt(canvas, 0, 0));
}

test "the second hand shows only when asked" {
    const side = faceSize(test_size);
    const pixels = try std.testing.allocator.alloc(u32, side * side);
    defer std.testing.allocator.free(pixels);
    const canvas = Canvas{ .pixels = pixels, .width = side, .height = side };
    const middle = side / 2;

    @memset(pixels, black.toXrgb());
    paint(canvas, test_size, .{ .hour = 12, .minute = 0, .second = 30 }, true, test_colours);
    // Thirty seconds points straight down.
    // The thin hand is anti-aliased, so check for red over the blue plate.
    try std.testing.expect(Rgb.fromXrgb(pixelAt(canvas, middle, middle + 25)).red > 100);

    @memset(pixels, black.toXrgb());
    paint(canvas, test_size, .{ .hour = 12, .minute = 0, .second = 30 }, false, test_colours);
    try std.testing.expectEqual(plate.toXrgb(), pixelAt(canvas, middle, middle + 25));
}
