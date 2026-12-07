// SPDX-License-Identifier: GPL-3.0-or-later
//! How a card looks part of the way through opening or closing: it unrolls
//! from the bar (only the rows nearest the bar show, with rounded corners
//! on the part that shows) while its content fades in from the plain card
//! colour. The fade pre-mixes colours, so the buffer needs no extra alpha.
//! Fully shown, the card is exactly what `card.finish` makes.

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const card = @import("widgets/card.zig");

/// The edge the card grows from: the one nearest the bar.
pub const Edge = enum { top, bottom };

/// Largest amount `Rgb.mix` takes.
const full_mix = 255;
/// A see-through pixel (premultiplied ARGB with zero alpha).
const clear_pixel: u32 = 0;

/// Finishes a drawn card shown `progress` of the way, from 0 (nothing) to
/// 1 (the whole card). Call last, instead of `card.finish`.
pub fn finish(canvas: Canvas, palette: *const theme.Palette, progress: f32, edge: Edge) void {
    if (progress >= 1) return card.finish(canvas);
    fadeTowards(canvas, palette.surface_container, progress);
    const rows = visibleRows(canvas.height, progress);
    const pixel_count = @as(usize, rows) * canvas.width;
    const split = switch (edge) {
        .top => pixel_count,
        .bottom => canvas.pixels.len - pixel_count,
    };
    const shown = switch (edge) {
        .top => canvas.pixels[0..split],
        .bottom => canvas.pixels[split..],
    };
    const hidden = switch (edge) {
        .top => canvas.pixels[split..],
        .bottom => canvas.pixels[0..split],
    };
    @memset(hidden, clear_pixel);
    if (rows == 0) return;
    card.finish(.{ .pixels = shown, .width = canvas.width, .height = rows });
}

// Rows of `height` that show at `progress`, rounded to whole pixels.
fn visibleRows(height: u32, progress: f32) u32 {
    const clamped = std.math.clamp(progress, 0, 1);
    return @intFromFloat(@round(clamped * @as(f32, @floatFromInt(height))));
}

// Mixes every pixel towards `colour`: all the way at progress 0, not at all
// at 1. Pixels that already have the card colour stay as they are.
fn fadeTowards(canvas: Canvas, colour: theme.Rgb, progress: f32) void {
    const clamped = std.math.clamp(progress, 0, 1);
    const amount: u8 = @intFromFloat(@round((1 - clamped) * full_mix));
    if (amount == 0) return;
    for (canvas.pixels) |*pixel| {
        pixel.* = theme.Rgb.fromXrgb(pixel.*).mix(colour, amount).toXrgb();
    }
}

const testing = std.testing;
const test_width = 30;
const test_height = 40;
const content_row = test_height / 4;
const ink = theme.Rgb.fromXrgb(0xffffff);

fn drawTestCard(pixels: *[test_width * test_height]u32, palette: *const theme.Palette) Canvas {
    const canvas = Canvas{ .pixels = pixels, .width = test_width, .height = test_height };
    card.drawBackground(canvas, palette);
    // One line of "content" a quarter of the way down.
    @memset(pixels[content_row * test_width ..][0..test_width], ink.toXrgb());
    return canvas;
}

test "a fully shown card is the plain finished card" {
    const palette = theme.Palette{};
    var revealed: [test_width * test_height]u32 = undefined;
    var plain: [test_width * test_height]u32 = undefined;
    finish(drawTestCard(&revealed, &palette), &palette, 1, .top);
    card.finish(drawTestCard(&plain, &palette));
    try testing.expectEqualSlices(u32, &plain, &revealed);
}

test "half way the far half is see-through and the content is faded" {
    const palette = theme.Palette{};
    var pixels: [test_width * test_height]u32 = undefined;
    finish(drawTestCard(&pixels, &palette), &palette, 0.5, .top);
    const above_content = (content_row / 2) * test_width + test_width / 2;
    try testing.expectEqual(palette.surface_container.toXrgb(), pixels[above_content] & 0x00ffffff);
    try testing.expectEqual(clear_pixel, pixels[(test_height - 2) * test_width + test_width / 2]);
    const content = pixels[content_row * test_width + test_width / 2] & 0x00ffffff;
    try testing.expect(content != ink.toXrgb());
    try testing.expect(content != palette.surface_container.toXrgb());
}

test "a card under a bottom bar grows from the bottom" {
    const palette = theme.Palette{};
    var pixels: [test_width * test_height]u32 = undefined;
    finish(drawTestCard(&pixels, &palette), &palette, 0.25, .bottom);
    try testing.expectEqual(clear_pixel, pixels[test_width / 2]);
    const near_bottom = (test_height - 4) * test_width + test_width / 2;
    try testing.expectEqual(palette.surface_container.toXrgb(), pixels[near_bottom] & 0x00ffffff);
}

test "nothing shows at the start" {
    const palette = theme.Palette{};
    var pixels: [test_width * test_height]u32 = undefined;
    finish(drawTestCard(&pixels, &palette), &palette, 0, .top);
    for (pixels) |pixel| try testing.expectEqual(clear_pixel, pixel);
}

test "visible rows round to whole pixels" {
    try testing.expectEqual(@as(u32, 0), visibleRows(100, 0));
    try testing.expectEqual(@as(u32, 50), visibleRows(100, 0.5));
    try testing.expectEqual(@as(u32, 100), visibleRows(100, 1.2));
}
