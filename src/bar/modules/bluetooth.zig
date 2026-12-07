// SPDX-License-Identifier: GPL-3.0-or-later
//! The bluetooth module: one icon for off, on or a device connected. Without
//! an icon font there is nothing to draw, so it takes no room.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const IconSet = @import("../../draw/icon_set.zig").IconSet;
const layout = @import("../layout.zig");
const bluetooth_state = @import("../../bluetooth/bluetooth_state.zig");

const PaintContext = @import("paint_context.zig").PaintContext;

const Reading = bluetooth_state.Reading;

/// The bluetooth module of one bar.
pub const Bluetooth = struct {
    reading: Reading = .{},

    /// Keeps `reading` and returns true when it differs from the one shown.
    pub fn take(self: *Bluetooth, reading: Reading) bool {
        if (std.meta.eql(reading, self.reading)) return false;
        self.reading = reading;
        return true;
    }

    /// Returns how wide the module is; 0 without an icon font.
    pub fn width(self: *const Bluetooth, context: *const PaintContext) !u32 {
        const set = context.icons orelse return 0;
        return try set.width(self.reading.iconName());
    }

    /// Draws the icon with its left edge at `x`, centred on the bar.
    pub fn draw(self: *const Bluetooth, context: *const PaintContext, canvas: Canvas, x: i32) !void {
        const set = context.icons orelse return;
        const colour = if (self.reading.powered) context.palette.on_surface else context.palette.on_surface_variant;
        const metrics = set.metrics();
        const baseline = layout.centredBaseline(context.height, metrics.ascent, metrics.descent);
        try set.draw(canvas, x, baseline, self.reading.iconName(), colour);
    }
};

test "without an icon font the module takes no room" {
    const module = Bluetooth{};
    try std.testing.expectEqual(@as(u32, 0), try module.width(&test_context));
}

test "only a different reading asks for a redraw" {
    var module = Bluetooth{};
    const other: Reading = .{ .powered = true };
    try std.testing.expect(!module.take(.{}));
    try std.testing.expect(module.take(other));
    try std.testing.expect(!module.take(other));
}

// A context whose font is never touched, for modules decided before drawing.
const test_context = PaintContext{ .font = undefined, .icons = null, .palette = &theme.Palette{}, .height = 30, .baseline = 20 };

const font_face = @import("../../text/font_face.zig");

const test_family = "Material Icons";
const test_pixel_size = 24;
const test_side = 32;
const test_baseline = 26;

test "every bluetooth icon is drawn" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const icons = IconSet.open(std.testing.allocator, library, test_family, test_pixel_size) catch |err| switch (err) {
        // The test font is an optional package; without it there is nothing to check.
        error.FamilyNotInstalled => return error.SkipZigTest,
        else => return err,
    };
    defer icons.close();

    const readings = [_]Reading{ .{}, .{ .powered = true }, .{ .powered = true, .connected = 1 } };
    for (readings) |reading| {
        var pixels: [test_side * test_side]u32 = @splat(0);
        const canvas = Canvas{ .pixels = &pixels, .width = test_side, .height = test_side };
        try icons.draw(canvas, 0, test_baseline, reading.iconName(), .{ .red = 255, .green = 255, .blue = 255 });
        try std.testing.expect(std.mem.count(u32, &pixels, &.{0}) < pixels.len);
    }
}
