// SPDX-License-Identifier: GPL-3.0-or-later
//! The card a popout draws on: the whole surface in `surface_container`
//! with rounded corners. The surface's buffer has an alpha channel; widgets
//! draw opaque colours as usual and `finish` then makes the corners
//! see-through, so the desktop shows past the curve.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");

/// Corner radius of the card in pixels.
pub const radius = 14;

/// Alpha of a fully opaque pixel, kept in the top byte (ARGB8888).
const opaque_alpha: u32 = 0xff;
const alpha_shift = 24;
const channel_mask: u32 = 0xff;

/// Fills the card with its background colour. Call first.
pub fn drawBackground(canvas: Canvas, palette: *const theme.Palette) void {
    canvas.fill(palette.surface_container);
}

/// Makes every pixel opaque except the rounded-off corners, which become
/// see-through, with a soft edge. Call last, after every widget drew.
pub fn finish(canvas: Canvas) void {
    for (canvas.pixels) |*pixel| pixel.* |= opaque_alpha << alpha_shift;
    const corner = @min(radius, @min(canvas.width, canvas.height) / 2);
    var row: u32 = 0;
    while (row < corner) : (row += 1) {
        var column: u32 = 0;
        while (column < corner) : (column += 1) {
            const coverage = shapes.cornerCoverage(canvas.width, canvas.height, corner, column, row);
            const far_column = canvas.width - 1 - column;
            const far_row = canvas.height - 1 - row;
            fadePixel(canvas, column, row, coverage);
            fadePixel(canvas, far_column, row, coverage);
            fadePixel(canvas, column, far_row, coverage);
            fadePixel(canvas, far_column, far_row, coverage);
        }
    }
}

// Scales the pixel by `coverage`, the premultiplied alpha the compositor
// expects: colour and alpha shrink together.
fn fadePixel(canvas: Canvas, column: u32, row: u32, coverage: u8) void {
    const pixel = &canvas.pixels[@as(usize, row) * canvas.width + column];
    var faded: u32 = 0;
    var shift: u5 = 0;
    while (true) : (shift += 8) {
        const channel = (pixel.* >> shift) & channel_mask;
        faded |= (channel * coverage / channel_mask) << shift;
        if (shift == alpha_shift) break;
    }
    pixel.* = faded;
}

test "finish leaves the middle opaque and the very corners see-through" {
    const side = 40;
    var pixels: [side * side]u32 = undefined;
    const canvas = Canvas{ .pixels = &pixels, .width = side, .height = side };
    const palette = theme.Palette{};
    drawBackground(canvas, &palette);
    finish(canvas);

    const middle = pixels[(side / 2) * side + side / 2];
    try std.testing.expectEqual(opaque_alpha, middle >> alpha_shift);
    try std.testing.expectEqual(palette.surface_container.toXrgb(), middle & 0x00ffffff);
    for ([_]usize{ 0, side - 1, (side - 1) * side, side * side - 1 }) |corner_index| {
        try std.testing.expectEqual(@as(u32, 0), pixels[corner_index]);
    }
    // An edge pixel away from the corners stays fully opaque.
    try std.testing.expectEqual(opaque_alpha, pixels[side / 2] >> alpha_shift);
}
