// SPDX-License-Identifier: GPL-3.0-or-later
//! The battery popout: a big battery icon with the charge, what the battery
//! is doing, and UPower's estimate of the time to empty or to full.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;
const battery_state = @import("../battery/battery_state.zig");
const paint_kit = @import("widgets/paint_kit.zig");
const header_row = @import("widgets/header_row.zig");
const text_row = @import("widgets/text_row.zig");
const popout_input = @import("popout_input.zig");

const Reading = battery_state.Reading;
const padding = paint_kit.card_padding;
const gap = paint_kit.row_gap;

/// Size of the card in pixels.
pub const width = 260;
pub const height = padding + header_row.height + gap + hero_height + gap + 2 * text_row.height + gap + padding;
/// Height of the row with the big icon and the charge.
const hero_height = 56;
/// What the second row says when UPower has no estimate.
const no_estimate = "unknown";
/// The header's icon. Fixed, as the big icon below shows the level.
const header_icon = "battery_full";

const content_width = width - 2 * padding;
const header_top = padding;
const hero_top = header_top + header_row.height + gap;
const state_top = hero_top + hero_height + gap;
const time_top = state_top + text_row.height + gap;

/// Draws the content onto the card.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, reading: Reading) !void {
    try header_row.draw(kit, canvas, padding, header_top, content_width, header_icon, "Battery");
    if (!reading.present) {
        try kit.drawText(canvas, padding, hero_top, hero_height, "No battery", kit.palette.on_surface_variant);
        return;
    }
    try drawHero(kit, canvas, reading);
    try text_row.draw(kit, canvas, padding, state_top, content_width, "State", reading.state.title());
    var buffer: [battery_state.duration_capacity]u8 = undefined;
    const remaining = reading.remaining() orelse Reading.Remaining{ .label = "Time left", .seconds = 0 };
    const value = if (remaining.seconds > 0) battery_state.durationText(remaining.seconds, &buffer) else no_estimate;
    try text_row.draw(kit, canvas, padding, time_top, content_width, remaining.label, value);
}

/// What a pointer input at `x`, `y` on the card asks for.
pub fn actionAt(input: popout_input.Input, x: f64, y: f64) ?popout_input.Action {
    if (input != .press) return null;
    if (header_row.hitsClose(padding, header_top, content_width, x, y)) return .close;
    return null;
}

// The big icon in the warning colour when low, and the charge beside it.
fn drawHero(kit: paint_kit.Kit, canvas: Canvas, reading: Reading) !void {
    const colour = if (reading.isLow()) kit.palette.@"error" else kit.palette.primary;
    const icon_width = try paint_kit.Kit.drawIcon(canvas, kit.big_icons, padding, hero_top, hero_height, reading.iconName(), colour);
    const text_x = padding + @as(i32, @intCast(icon_width + paint_kit.icon_gap));
    var buffer: [battery_state.text_capacity]u8 = undefined;
    try kit.drawText(canvas, text_x, hero_top, hero_height, reading.percentText(&buffer), kit.palette.on_surface);
}

test "a click on the close spot closes the card, elsewhere nothing" {
    const spot = header_row.closeSpot(padding, header_top, content_width);
    const spot_x: f64 = @floatFromInt(spot.x + 2);
    const spot_y: f64 = @floatFromInt(spot.y + 2);
    try std.testing.expectEqual(@as(?popout_input.Action, .close), actionAt(.press, spot_x, spot_y));
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.{ .scroll = 1 }, spot_x, spot_y));
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.press, padding, @floatFromInt(state_top)));
}
