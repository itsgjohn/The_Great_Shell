// SPDX-License-Identifier: GPL-3.0-or-later
//! The title row at the top of a section (an icon and a name), so each
//! block of the panel says what it is.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const paint_kit = @import("../../popout/widgets/paint_kit.zig");
const Section = @import("../../config/schema.zig").ControlsSection;

/// Height of the row in pixels.
pub const height = 28;

/// The name shown for `section`.
pub fn titleOf(section: Section) []const u8 {
    return switch (section) {
        .header => "",
        .toggles => "Quick toggles",
        .levels => "Levels",
        .connections => "Connections",
        .media => "Media",
        .notifications => "Notifications",
    };
}

/// The icon font ligature shown before the name.
pub fn iconOf(section: Section) []const u8 {
    return switch (section) {
        .header => "",
        .toggles => "toggle_on",
        .levels => "tune",
        .connections => "wifi",
        .media => "music_note",
        .notifications => "notifications",
    };
}

/// Draws the title row of `section` at the top of `area`.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, area: shapes.Rect, section: Section) !void {
    const icon_width = try paint_kit.Kit.drawIcon(canvas, kit.icons, area.x, area.y, height, iconOf(section), kit.palette.primary);
    const text_x = if (icon_width == 0) area.x else area.x + @as(i32, @intCast(icon_width + paint_kit.icon_gap));
    try kit.drawText(canvas, text_x, area.y, height, titleOf(section), kit.palette.on_surface);
}

test "every section but the header has a title and an icon" {
    for (std.enums.values(Section)) |section| {
        const has_title = section != .header;
        try std.testing.expectEqual(has_title, titleOf(section).len > 0);
        try std.testing.expectEqual(has_title, iconOf(section).len > 0);
    }
}
