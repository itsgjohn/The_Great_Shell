// SPDX-License-Identifier: GPL-3.0-or-later
//! The battery module: a charge icon and the percent as text, hidden when
//! the machine has no battery. Without an icon font only the text shows.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const IconSet = @import("../../draw/icon_set.zig").IconSet;
const layout = @import("../layout.zig");
const battery_state = @import("../../battery/battery_state.zig");

const PaintContext = @import("paint_context.zig").PaintContext;

const Reading = battery_state.Reading;

/// Space between the icon and the percent.
pub const icon_gap: u32 = 4;

/// The battery module of one bar.
pub const Battery = struct {
    reading: Reading = .{},

    /// Keeps `reading` and returns true when it looks different from the one
    /// shown. The estimates stay in the popout, so they do not count.
    pub fn take(self: *Battery, reading: Reading) bool {
        const visible = !reading.looksLike(self.reading);
        self.reading = reading;
        return visible;
    }

    /// Returns how wide the module is; 0 hides it.
    pub fn width(self: *const Battery, context: *const PaintContext) !u32 {
        if (!self.reading.present) return 0;
        var buffer: [battery_state.text_capacity]u8 = undefined;
        const text_width = try context.font.measure(self.reading.percentText(&buffer));
        const set = context.icons orelse return text_width;
        return try set.width(self.reading.iconName()) + icon_gap + text_width;
    }

    /// Draws the module with its left edge at `x`. A low battery is drawn in
    /// the palette's error colour.
    pub fn draw(self: *const Battery, context: *const PaintContext, canvas: Canvas, x: i32) !void {
        const colour = if (self.reading.isLow()) context.palette.@"error" else context.palette.on_surface;
        var text_x = x;
        if (context.icons) |set| {
            const metrics = set.metrics();
            const baseline = layout.centredBaseline(context.height, metrics.ascent, metrics.descent);
            const name = self.reading.iconName();
            try set.draw(canvas, x, baseline, name, colour);
            text_x += @as(i32, @intCast(try set.width(name) + icon_gap));
        }
        var buffer: [battery_state.text_capacity]u8 = undefined;
        try context.font.draw(canvas, text_x, context.baseline, self.reading.percentText(&buffer), colour);
    }
};

test "a battery that is not there takes no room" {
    // Hidden before any font is touched.
    const battery = Battery{};
    try std.testing.expectEqual(@as(u32, 0), try battery.width(&test_context));
}

test "only a visible change asks for a redraw" {
    var battery = Battery{};
    const reading = Reading{ .present = true, .percent = 50, .state = .discharging };
    try std.testing.expect(battery.take(reading));
    try std.testing.expect(!battery.take(reading));
    try std.testing.expect(battery.take(.{ .present = true, .percent = 49, .state = .discharging }));
}

// A context whose font is never touched, for modules decided before drawing.
const test_context = PaintContext{ .font = undefined, .icons = null, .palette = &theme.Palette{}, .height = 30, .baseline = 20 };

const font_face = @import("../../text/font_face.zig");

const test_family = "Material Icons";
const test_pixel_size = 24;
const test_side = 32;
const test_baseline = 26;

// The test font is the old "Material Icons", which has these three names but
// not the `battery_N_bar` levels that the default "Material Symbols Rounded"
// has, so only these are drawn here.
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
        .{ .present = true, .percent = 50, .state = .charging },
        .{ .present = true, .percent = 100, .state = .fully_charged },
        .{ .present = true, .percent = 5, .state = .discharging },
    };
    for (readings) |reading| {
        var pixels: [test_side * test_side]u32 = @splat(0);
        const canvas = Canvas{ .pixels = &pixels, .width = test_side, .height = test_side };
        try icons.draw(canvas, 0, test_baseline, reading.iconName(), .{ .red = 255, .green = 255, .blue = 255 });
        try std.testing.expect(std.mem.count(u32, &pixels, &.{0}) < pixels.len);
    }
}
