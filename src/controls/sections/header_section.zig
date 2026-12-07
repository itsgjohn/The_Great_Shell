// SPDX-License-Identifier: GPL-3.0-or-later
//! The header section: who is logged in and how long the machine has been
//! up on the left, and on the right a settings button (when `[controls]
//! settings_command` is set) and a power button (when `[power]` is on).

const std = @import("std");
const schema = @import("../../config/schema.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const paint_kit = @import("../../popout/widgets/paint_kit.zig");
const icon_button = @import("../../popout/widgets/icon_button.zig");
const fit_text = @import("../../text/fit_text.zig");
const FixedText = @import("../../mango/mango_state.zig").FixedText;
const system_info = @import("../system_info.zig");
const focus_ring = @import("focus_ring.zig");

const Rect = shapes.Rect;

/// Height of the section in pixels.
pub const height = 56;
/// Height of the name line and of the uptime line under it.
const line_height = 24;
/// Space between the two buttons.
const button_gap = 8;
const user_icon = "account_circle";

/// The buttons the header can have, in the order they sit, left to right.
pub const Button = enum {
    settings,
    power,

    /// The icon font ligature drawn on the button.
    pub fn iconName(self: Button) []const u8 {
        return switch (self) {
            .settings => "settings",
            .power => "power_settings_new",
        };
    }
};

const button_count = @typeInfo(Button).@"enum".field_names.len;

/// The uptime as shown, such as "up 3 h 12 min".
pub const UptimeText = FixedText(system_info.uptime_text_capacity);

/// What the header shows.
pub const Content = struct {
    user: schema.Name = .{},
    uptime: UptimeText = .{},
    /// Show the settings button.
    settings: bool = false,
    /// Show the power button.
    power: bool = false,

    /// The buttons shown, in order; they are the section's focus targets.
    pub fn buttons(self: *const Content, buffer: *[button_count]Button) []const Button {
        var len: usize = 0;
        if (self.settings) {
            buffer[len] = .settings;
            len += 1;
        }
        if (self.power) {
            buffer[len] = .power;
            len += 1;
        }
        return buffer[0..len];
    }

    /// How many controls take the keyboard focus.
    pub fn focusCount(self: *const Content) u8 {
        var buffer: [button_count]Button = undefined;
        return @intCast(self.buttons(&buffer).len);
    }

    /// The button with focus number `index`, or null.
    pub fn buttonOf(self: *const Content, index: u8) ?Button {
        var buffer: [button_count]Button = undefined;
        const shown = self.buttons(&buffer);
        if (index >= shown.len) return null;
        return shown[index];
    }
};

/// Where button number `index` sits in a header drawn in `area`, with
/// `count` buttons right-aligned.
pub fn buttonArea(area: Rect, count: usize, index: usize) Rect {
    const from_right: i32 = @intCast((count - index) * (icon_button.side + button_gap) - button_gap);
    const x = area.x + @as(i32, @intCast(area.width)) - from_right;
    const top = area.y + @divTrunc(@as(i32, @intCast(area.height)) - icon_button.side, 2);
    return icon_button.area(x, top);
}

/// The focus number of the button under `x`, `y`, or null.
pub fn buttonAt(area: Rect, content: *const Content, x: f64, y: f64) ?u8 {
    const count = content.focusCount();
    for (0..count) |index| {
        if (paint_kit.rectContains(buttonArea(area, count, index), x, y)) return @intCast(index);
    }
    return null;
}

/// Draws the header in `area`. `focused` and `hovered` are focus numbers of
/// buttons, or null.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, area: Rect, content: *const Content, focused: ?u8, hovered: ?u8) !void {
    var buffer: [button_count]Button = undefined;
    const shown = content.buttons(&buffer);
    const buttons_width: u32 = @intCast(shown.len * (icon_button.side + button_gap));
    try drawIdentity(kit, canvas, area, area.width -| buttons_width, content);
    for (shown, 0..) |button, position| {
        const index: u8 = @intCast(position);
        const spot = buttonArea(area, shown.len, position);
        if (focused == index) focus_ring.drawAroundCircle(canvas, spot, kit.palette.primary);
        const lit: f32 = if (hovered == index) 1 else 0;
        try icon_button.draw(kit, canvas, spot.x, spot.y, button.iconName(), .plain, lit);
    }
}

// The user icon, the name and the uptime under it, kept within `width`.
fn drawIdentity(kit: paint_kit.Kit, canvas: Canvas, area: Rect, width: u32, content: *const Content) !void {
    const palette = kit.palette;
    const icon_width = try paint_kit.Kit.drawIcon(canvas, kit.icons, area.x, area.y, area.height, user_icon, palette.primary);
    const text_x = if (icon_width == 0) area.x else area.x + @as(i32, @intCast(icon_width + paint_kit.icon_gap));
    const text_width = width -| @as(u32, @intCast(text_x - area.x));
    const top = area.y + @divTrunc(@as(i32, @intCast(area.height)) - 2 * line_height, 2);
    var fit_buffer: [fit_text.buffer_capacity]u8 = undefined;
    const name = try fit_text.fitText(kit.font, content.user.slice(), text_width, &fit_buffer);
    try kit.drawText(canvas, text_x, top, line_height, name, palette.on_surface);
    try kit.drawText(canvas, text_x, top + line_height, line_height, content.uptime.slice(), palette.on_surface_variant);
}

const testing = std.testing;

test "the buttons shown follow the settings" {
    var content = Content{};
    try testing.expectEqual(@as(u8, 0), content.focusCount());
    content.power = true;
    try testing.expectEqual(@as(?Button, .power), content.buttonOf(0));
    content.settings = true;
    try testing.expectEqual(@as(u8, 2), content.focusCount());
    try testing.expectEqual(@as(?Button, .settings), content.buttonOf(0));
    try testing.expectEqual(@as(?Button, .power), content.buttonOf(1));
    try testing.expectEqual(@as(?Button, null), content.buttonOf(2));
}

test "the buttons sit at the right end and are found by the pointer" {
    const area = Rect{ .x = 16, .y = 16, .width = 348, .height = height };
    const content = Content{ .settings = true, .power = true };
    const last = buttonArea(area, 2, 1);
    try testing.expectEqual(area.x + @as(i32, @intCast(area.width)), last.x + icon_button.side);
    const first = buttonArea(area, 2, 0);
    try testing.expect(first.x + icon_button.side + button_gap == last.x);
    try testing.expectEqual(@as(?u8, 1), buttonAt(area, &content, @floatFromInt(last.x + 5), @floatFromInt(last.y + 5)));
    try testing.expectEqual(@as(?u8, null), buttonAt(area, &content, @floatFromInt(area.x + 5), @floatFromInt(area.y + 5)));
}
