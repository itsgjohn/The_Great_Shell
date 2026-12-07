// SPDX-License-Identifier: GPL-3.0-or-later
//! The media section: the title and artist of the playing track with
//! previous, play-pause and next buttons beside them. With no player the
//! section is left out.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const music_state = @import("../../music/music_state.zig");
const music_popout = @import("../../popout/music_popout.zig");
const paint_kit = @import("../../popout/widgets/paint_kit.zig");
const icon_button = @import("../../popout/widgets/icon_button.zig");
const fit_text = @import("../../text/fit_text.zig");
const theme = @import("../../theme.zig");
const section_title = @import("section_title.zig");
const focus_ring = @import("focus_ring.zig");
const pointed = @import("pointed.zig");

const Rect = shapes.Rect;
const Reading = music_state.Reading;
const Control = music_state.Control;

/// Height of the line of the title and of the artist.
const line_height = 24;
/// Space between two buttons, and between the text and the buttons.
const button_gap = 8;
const text_gap = 12;
/// The buttons left to right; their numbers are the focus numbers.
const controls = [_]Control{ .previous, .play_pause, .next };
const buttons_width: u32 = controls.len * icon_button.side + (controls.len - 1) * button_gap;

/// Height of the section; 0 with no player.
pub fn height(music: *const Reading) u32 {
    if (!music.available) return 0;
    return section_title.height + icon_button.side;
}

/// How many controls take the keyboard focus.
pub fn focusCount(music: *const Reading) u8 {
    return if (music.available) controls.len else 0;
}

fn buttonArea(area: Rect, index: usize) Rect {
    const left = area.x + @as(i32, @intCast(area.width)) - @as(i32, buttons_width);
    return icon_button.area(left + @as(i32, @intCast(index * (icon_button.side + button_gap))), area.y + @as(i32, section_title.height));
}

/// The button under `x`, `y`, or null.
pub fn controlAt(area: Rect, music: *const Reading, x: f64, y: f64) ?pointed.Pointed {
    if (!music.available) return null;
    for (0..controls.len) |index| {
        const spot = buttonArea(area, index);
        if (icon_button.hits(spot.x, spot.y, x, y)) return .{ .index = @intCast(index) };
    }
    return null;
}

/// What using button `index` asks for.
pub fn activate(music: *const Reading, index: u8) pointed.Activation {
    if (!music.available or index >= controls.len) return .none;
    return .{ .action = .{ .music = controls[index] } };
}

/// Draws the section in `area`.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, area: Rect, music: *const Reading, focused: ?u8, hovered: ?u8) !void {
    try section_title.draw(kit, canvas, area, .media);
    if (!music.available) return;
    try drawTrack(kit, canvas, area, music);
    for (controls, 0..) |control, index| {
        const spot = buttonArea(area, index);
        const number: u8 = @intCast(index);
        if (focused == number) focus_ring.drawAroundCircle(canvas, spot, kit.palette.primary);
        const style: icon_button.Style = if (control == .play_pause) .main else .plain;
        const lit: f32 = if (hovered == number) 1 else 0;
        try icon_button.draw(kit, canvas, spot.x, spot.y, music_popout.iconOf(control, music), style, lit);
    }
}

// Title above artist, each cut to the room left of the buttons.
fn drawTrack(kit: paint_kit.Kit, canvas: Canvas, area: Rect, music: *const Reading) !void {
    const room = area.width -| (buttons_width + text_gap);
    const top = area.y + section_title.height + @divTrunc(@as(i32, icon_button.side) - 2 * line_height, 2);
    const title = if (music.title.isEmpty()) music_popout.unknown_title else music.title.slice();
    try drawFitted(kit, canvas, area.x, top, room, title, kit.palette.on_surface);
    try drawFitted(kit, canvas, area.x, top + line_height, room, music.artist.slice(), kit.palette.on_surface_variant);
}

fn drawFitted(kit: paint_kit.Kit, canvas: Canvas, x: i32, top: i32, room: u32, text: []const u8, colour: theme.Rgb) !void {
    if (text.len == 0) return;
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const fitted = try fit_text.fitText(kit.font, text, room, &buffer);
    try kit.drawText(canvas, x, top, line_height, fitted, colour);
}

const testing = std.testing;

test "no player means no section and no controls" {
    const music = Reading{};
    try testing.expectEqual(@as(u32, 0), height(&music));
    try testing.expectEqual(@as(u8, 0), focusCount(&music));
    try testing.expectEqual(pointed.Activation.none, activate(&music, 1));
}

test "the three buttons sit at the right end and reach the player" {
    const music = Reading{ .available = true };
    const area = Rect{ .x = 16, .y = 16, .width = 348, .height = 80 };
    const last = buttonArea(area, 2);
    try testing.expectEqual(area.x + @as(i32, @intCast(area.width)), last.x + icon_button.side);
    const found = controlAt(area, &music, @floatFromInt(last.x + 3), @floatFromInt(last.y + 3));
    try testing.expectEqual(@as(?pointed.Pointed, .{ .index = 2 }), found);
    try testing.expectEqual(pointed.Activation{ .action = .{ .music = .play_pause } }, activate(&music, 1));
}
