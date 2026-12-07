// SPDX-License-Identifier: GPL-3.0-or-later
//! The network module: one icon for wifi strength, a wired link or no
//! connection. Without an icon font there is nothing to draw, so it takes no
//! room.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const IconSet = @import("../../draw/icon_set.zig").IconSet;
const layout = @import("../layout.zig");
const network_state = @import("../../network/network_state.zig");

const Reading = network_state.Reading;

/// Returns how wide the module is for `reading`; 0 hides it.
pub fn width(icons: ?IconSet, reading: Reading) !u32 {
    const set = icons orelse return 0;
    return try set.width(reading.iconName());
}

/// Draws the icon with its left edge at `x`, centred on a bar `bar_height`
/// high. No connection is drawn dimmed.
pub fn draw(
    canvas: Canvas,
    x: i32,
    bar_height: u32,
    icons: ?IconSet,
    reading: Reading,
    palette: *const theme.Palette,
) !void {
    const set = icons orelse return;
    const colour = if (reading.kind == .offline) palette.on_surface_variant else palette.on_surface;
    const metrics = set.metrics();
    const baseline = layout.centredBaseline(bar_height, metrics.ascent, metrics.descent);
    try set.draw(canvas, x, baseline, reading.iconName(), colour);
}

test "without an icon font the module takes no room" {
    try std.testing.expectEqual(@as(u32, 0), try width(null, .{}));
}

const font_face = @import("../../text/font_face.zig");

const test_family = "Material Icons";
const test_pixel_size = 24;
const test_side = 32;
const test_baseline = 26;

// The test font is the old "Material Icons", which has `wifi` and
// `signal_wifi_off` but neither `lan` nor the `network_wifi_N_bar` levels
// that the default "Material Symbols Rounded" has, so only those two are drawn.
test "the icons both Material fonts have are drawn" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const icons = IconSet.open(std.testing.allocator, library, test_family, test_pixel_size) catch |err| switch (err) {
        // The test font is an optional package; without it there is nothing to check.
        error.FamilyNotInstalled => return error.SkipZigTest,
        else => return err,
    };
    defer icons.close();

    const readings = [_]Reading{
        .{ .kind = .wifi, .strength = 90 },
        .{},
    };
    for (readings) |reading| {
        var pixels: [test_side * test_side]u32 = @splat(0);
        const canvas = Canvas{ .pixels = &pixels, .width = test_side, .height = test_side };
        try icons.draw(canvas, 0, test_baseline, reading.iconName(), .{ .red = 255, .green = 255, .blue = 255 });
        try std.testing.expect(std.mem.count(u32, &pixels, &.{0}) < pixels.len);
    }
}
