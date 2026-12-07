// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws one output's screenshot overlay: the frozen screen dimmed, the
//! chosen rectangle clear with an outline, the marks on it, the toolbar
//! under it and a hint naming the mode.

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const Font = @import("../text/font.zig").Font;
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const area = @import("area.zig");
const toolbar = @import("toolbar.zig");
const Mode = @import("selection.zig").Mode;
const Scene = @import("screenshot_session.zig").Scene;
const markStyle = @import("screenshot_session.zig").markStyle;
const annotations_module = @import("annotations.zig");

const Rect = area.Rect;

/// How far the frozen screen moves towards `scrim` outside the selection, of 255.
pub const dim_amount: u8 = 128;
/// Width of the outline around the clear rectangle.
const outline_width = 2;
/// Corner radius of the toolbar, its buttons and the hint.
const corner_radius = 8;
/// The hint's distance from the top of the output, its height and side padding.
const hint_top = 16;
const hint_height = 32;
const hint_padding = 14;

/// Fills `dimmed` with `frozen` moved towards the scrim colour; both have
/// the same length.
pub fn dim(frozen: []const u32, dimmed: []u32, palette: *const theme.Palette) void {
    for (frozen, dimmed) |pixel, *out| out.* = theme.Rgb.fromXrgb(pixel).mix(palette.scrim, dim_amount).toXrgb();
}

/// Draws `scene` over `frozen` (the output's frozen screen at the canvas's
/// size) and `dimmed` (the same, dimmed).
pub fn draw(font: *Font, palette: *const theme.Palette, canvas: Canvas, frozen: []const u32, dimmed: []const u32, scene: Scene) !void {
    @memcpy(canvas.pixels, dimmed);
    if (scene.clear) |shown| {
        const rect = area.clampTo(shown, .{ .width = canvas.width, .height = canvas.height });
        copyRect(canvas, frozen, rect);
        if (scene.marks) |marks| {
            const placement = annotations_module.Placement{ .x = @as(f32, @floatFromInt(shown.x)), .y = @as(f32, @floatFromInt(shown.y)) };
            marks.draw(canvas, placement, markStyle(palette));
        }
        drawOutline(canvas, shown, palette.primary);
    }
    if (scene.toolbar) |bar| try drawToolbar(font, palette, canvas, bar, scene);
    if (scene.hint) |mode| try drawHint(font, palette, canvas, mode);
}

fn copyRect(canvas: Canvas, frozen: []const u32, rect: Rect) void {
    const left: usize = @intCast(rect.x);
    for (0..rect.height) |offset| {
        const start = (@as(usize, @intCast(rect.y)) + offset) * canvas.width + left;
        @memcpy(canvas.pixels[start..][0..rect.width], frozen[start..][0..rect.width]);
    }
}

// Just outside the rectangle, so the clear part shows exactly what is saved.
fn drawOutline(canvas: Canvas, rect: Rect, colour: theme.Rgb) void {
    const width = rect.width + 2 * outline_width;
    const height = rect.height + 2 * outline_width;
    const left = rect.x - outline_width;
    const top = rect.y - outline_width;
    const right = rect.x + @as(i32, @intCast(rect.width));
    const bottom = rect.y + @as(i32, @intCast(rect.height));
    shapes.fillRect(canvas, .{ .x = left, .y = top, .width = width, .height = outline_width }, colour);
    shapes.fillRect(canvas, .{ .x = left, .y = bottom, .width = width, .height = outline_width }, colour);
    shapes.fillRect(canvas, .{ .x = left, .y = top, .width = outline_width, .height = height }, colour);
    shapes.fillRect(canvas, .{ .x = right, .y = top, .width = outline_width, .height = height }, colour);
}

fn drawToolbar(font: *Font, palette: *const theme.Palette, canvas: Canvas, bar: Rect, scene: Scene) !void {
    shapes.fillRoundedRect(canvas, bar, corner_radius, palette.surface_container);
    const kit = paint_kit.Kit{ .font = font, .icons = null, .big_icons = null, .palette = palette };
    for (std.enums.values(toolbar.Button)) |button| {
        const rect = toolbar.buttonRect(bar, button);
        const active = scene.tool != null and button.tool() == scene.tool;
        const fill = if (active) palette.primary else palette.surface_container_high;
        const text_colour = if (active) palette.on_primary else palette.on_surface;
        shapes.fillRoundedRect(canvas, rect, corner_radius, fill);
        const label = button.label();
        const text_width: i32 = @intCast(try font.measure(label));
        const x = rect.x + @divFloor(@as(i32, @intCast(rect.width)) - text_width, 2);
        try kit.drawText(canvas, x, rect.y, rect.height, label, text_colour);
    }
}

fn drawHint(font: *Font, palette: *const theme.Palette, canvas: Canvas, mode: Mode) !void {
    var buffer: [128]u8 = undefined;
    const text = try std.fmt.bufPrint(&buffer, "{s}: {s}  ·  Space: mode  ·  Esc: cancel", .{ mode.label(), modeHelp(mode) });
    const text_width = try font.measure(text);
    const width = text_width + 2 * hint_padding;
    const left = @divFloor(@as(i32, @intCast(canvas.width)) - @as(i32, @intCast(width)), 2);
    const pill = Rect{ .x = left, .y = hint_top, .width = width, .height = hint_height };
    shapes.fillRoundedRect(canvas, pill, corner_radius, palette.surface_container);
    const kit = paint_kit.Kit{ .font = font, .icons = null, .big_icons = null, .palette = palette };
    try kit.drawText(canvas, left + hint_padding, hint_top, hint_height, text, palette.on_surface);
}

fn modeHelp(mode: Mode) []const u8 {
    return switch (mode) {
        .region => "drag to select",
        .output => "click an output",
        .window => "click a window",
    };
}

test "dimming moves every pixel about halfway to the scrim" {
    const frozen = [_]u32{ 0xffffff, 0x000000 };
    var dimmed: [2]u32 = undefined;
    dim(&frozen, &dimmed, &theme.Palette{});
    const half = theme.Rgb.fromXrgb(0xffffff).mix(.{ .red = 0, .green = 0, .blue = 0 }, dim_amount).toXrgb();
    try std.testing.expectEqual(half, dimmed[0]);
    try std.testing.expect(half > 0x707070 and half < 0x909090);
    try std.testing.expectEqual(@as(u32, 0x000000), dimmed[1]);
}

test "the clear rectangle shows the frozen pixels and the rest is dimmed" {
    const frozen: [16]u32 = @splat(0xffffff);
    var pixels: [16]u32 = @splat(0x101010);
    const canvas = Canvas{ .pixels = &pixels, .width = 4, .height = 4 };
    copyRect(canvas, &frozen, .{ .x = 1, .y = 1, .width = 2, .height = 2 });
    try std.testing.expectEqual(@as(u32, 0xffffff), pixels[5]);
    try std.testing.expectEqual(@as(u32, 0x101010), pixels[0]);
    try std.testing.expectEqual(@as(u32, 0x101010), pixels[7]);
}
