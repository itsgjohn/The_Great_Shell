// SPDX-License-Identifier: GPL-3.0-or-later
//! The music popout: the cover art (only a local PNG), the title, artist and
//! length of the track, and previous / play-pause / next buttons. The
//! position in the track is not shown.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;
const theme = @import("../theme.zig");
const music_state = @import("../music/music_state.zig");
const cover_art = @import("../music/cover_art.zig");
const fit_text = @import("../text/fit_text.zig");
const paint_kit = @import("widgets/paint_kit.zig");
const header_row = @import("widgets/header_row.zig");
const text_row = @import("widgets/text_row.zig");
const icon_button = @import("widgets/icon_button.zig");
const popout_input = @import("popout_input.zig");

const Reading = music_state.Reading;
const Cover = cover_art.Cover;
const Control = music_state.Control;
const padding = paint_kit.card_padding;
const gap = paint_kit.row_gap;

/// Size of the card in pixels.
pub const width = 300;
pub const height = padding + header_row.height + gap + hero_height + gap + icon_button.side + padding;

const hero_height = cover_art.cover_side;
/// Space between the cover and the text beside it.
const cover_gap = 12;
/// Space between two buttons.
const button_gap = 16;
const title = "Now playing";
const header_icon = "music_note";
const no_player_text = "Nothing is playing";
pub const unknown_title = "Unknown title";

const content_width = width - 2 * padding;
const header_top = padding;
const hero_top = header_top + header_row.height + gap;
const buttons_top = hero_top + hero_height + gap;
const buttons_width = 3 * icon_button.side + 2 * button_gap;
const buttons_left = padding + (content_width - buttons_width) / 2;
/// The buttons left to right.
const controls = [_]Control{ .previous, .play_pause, .next };

/// Draws the content onto the card.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, reading: *const Reading, cover: Cover) !void {
    try header_row.draw(kit, canvas, padding, header_top, content_width, header_icon, title);
    if (!reading.available) {
        try kit.drawText(canvas, padding, hero_top, hero_height, no_player_text, kit.palette.on_surface_variant);
        return;
    }
    var text_x: i32 = padding;
    if (cover.isShown()) {
        canvas.blendImage(padding, hero_top, cover.rgba, cover_art.cover_side, cover_art.cover_side);
        text_x += cover_art.cover_side + cover_gap;
    }
    try drawTrack(kit, canvas, text_x, reading);
    for (controls, 0..) |control, index| {
        const style: icon_button.Style = if (control == .play_pause) .main else .plain;
        try icon_button.draw(kit, canvas, buttonLeft(index), buttons_top, iconOf(control, reading), style, kit.hover.of(index));
    }
}

// Title, artist and length, one per row, each cut to the room left.
fn drawTrack(kit: paint_kit.Kit, canvas: Canvas, x: i32, reading: *const Reading) !void {
    const room: u32 = @intCast(padding + content_width - x);
    const title_text = if (reading.title.isEmpty()) unknown_title else reading.title.slice();
    try drawFitted(kit, canvas, x, hero_top, room, title_text, kit.palette.on_surface);
    try drawFitted(kit, canvas, x, hero_top + text_row.height, room, reading.artist.slice(), kit.palette.on_surface_variant);
    if (reading.length_us <= 0) return;
    var buffer: [music_state.length_capacity]u8 = undefined;
    const length = music_state.lengthText(reading.length_us, &buffer);
    try kit.drawText(canvas, x, hero_top + 2 * text_row.height, text_row.height, length, kit.palette.on_surface_variant);
}

fn drawFitted(kit: paint_kit.Kit, canvas: Canvas, x: i32, top: i32, room: u32, text: []const u8, colour: theme.Rgb) !void {
    if (text.len == 0) return;
    var buffer: [fit_text.buffer_capacity]u8 = undefined;
    const fitted = try fit_text.fitText(kit.font, text, room, &buffer);
    try kit.drawText(canvas, x, top, text_row.height, fitted, colour);
}

/// The icon of `control`'s button; play-pause shows what a press would do.
pub fn iconOf(control: Control, reading: *const Reading) []const u8 {
    return switch (control) {
        .previous => "skip_previous",
        .play_pause => reading.iconName(),
        .next => "skip_next",
    };
}

fn buttonLeft(index: usize) i32 {
    return buttons_left + @as(i32, @intCast(index * (icon_button.side + button_gap)));
}

/// What a pointer input at `x`, `y` on the card asks for.
pub fn actionAt(input: popout_input.Input, reading: *const Reading, x: f64, y: f64) ?popout_input.Action {
    if (input != .press) return null;
    if (header_row.hitsClose(padding, header_top, content_width, x, y)) return .close;
    if (!reading.available) return null;
    for (controls, 0..) |control, index| {
        if (icon_button.hits(buttonLeft(index), buttons_top, x, y)) return .{ .music = control };
    }
    return null;
}

/// The button under `x`, `y`, which lights up while hovered, or null.
pub fn hoverAt(reading: *const Reading, x: f64, y: f64) ?u8 {
    if (!reading.available) return null;
    for (0..controls.len) |index| {
        if (icon_button.hits(buttonLeft(index), buttons_top, x, y)) return @intCast(index);
    }
    return null;
}

const testing = std.testing;

fn buttonMiddle(index: usize) [2]f64 {
    const half = icon_button.side / 2;
    return .{ @floatFromInt(buttonLeft(index) + half), @floatFromInt(buttons_top + half) };
}

test "each button sends its control" {
    const reading = Reading{ .available = true };
    for (controls, 0..) |control, index| {
        const point = buttonMiddle(index);
        try testing.expectEqual(@as(?popout_input.Action, .{ .music = control }), actionAt(.press, &reading, point[0], point[1]));
    }
    const between: f64 = @floatFromInt(buttonLeft(1) - button_gap / 2);
    try testing.expectEqual(@as(?popout_input.Action, null), actionAt(.press, &reading, between, buttonMiddle(0)[1]));
}

test "without a player the buttons do nothing, the close spot still closes" {
    const point = buttonMiddle(1);
    try testing.expectEqual(@as(?popout_input.Action, null), actionAt(.press, &Reading{}, point[0], point[1]));
    try testing.expectEqual(@as(?popout_input.Action, null), actionAt(.{ .scroll = 1 }, &Reading{ .available = true }, point[0], point[1]));
    const spot = header_row.closeSpot(padding, header_top, content_width);
    const spot_x: f64 = @floatFromInt(spot.x + 2);
    const spot_y: f64 = @floatFromInt(spot.y + 2);
    try testing.expectEqual(@as(?popout_input.Action, .close), actionAt(.press, &Reading{}, spot_x, spot_y));
}

test "the buttons sit inside the card" {
    try testing.expect(buttons_left >= padding);
    try testing.expect(buttonLeft(2) + icon_button.side <= padding + content_width);
}
