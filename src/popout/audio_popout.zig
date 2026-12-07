// SPDX-License-Identifier: GPL-3.0-or-later
//! The audio popout: the output device's name, a volume slider with its
//! percent, a mute switch and the list of output devices, where a click
//! makes one the default.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;
const audio_state = @import("../audio/audio_state.zig");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("widgets/paint_kit.zig");
const header_row = @import("widgets/header_row.zig");
const list_row = @import("widgets/list_row.zig");
const slider = @import("widgets/slider.zig");
const text_row = @import("widgets/text_row.zig");
const toggle_button = @import("widgets/toggle_button.zig");
const popout_input = @import("popout_input.zig");

const Reading = audio_state.Reading;
const padding = paint_kit.card_padding;
const gap = paint_kit.row_gap;

/// Size of the card in pixels. The list always has room for every device
/// it can show, so the card does not change size while it is open.
pub const width = 280;
pub const height = padding + header_row.height + gap + slider.height + gap + toggle_button.height +
    gap + text_row.height + list_height + padding;

/// Space between two rows of the device list.
const list_gap = 4;
const list_height = audio_state.listed_sinks * list_row.height + (audio_state.listed_sinks - 1) * list_gap;
/// Room right of the slider for its percent.
const percent_room = 48;
/// How far above or below the slider a drag still counts as on it.
const drag_slack = 16;
/// What the percent shows without a default sink.
const no_percent = "--";
/// The icon of every device in the list.
const device_icon = "speaker";

const content_width = width - 2 * padding;
const slider_width = content_width - percent_room;
const header_top = padding;
const slider_top = header_top + header_row.height + gap;
const mute_top = slider_top + slider.height + gap;
const list_label_top = mute_top + toggle_button.height + gap;
const list_top = list_label_top + text_row.height;
const toggle_x = padding + content_width - toggle_button.width;

/// Draws the content onto the card.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, reading: *const Reading) !void {
    const title = if (reading.defaultSink()) |sink| sink.text() else "Audio";
    try header_row.draw(kit, canvas, padding, header_top, content_width, reading.iconName(), title);
    try drawVolume(kit, canvas, reading);
    try kit.drawText(canvas, padding, mute_top, toggle_button.height, "Mute", kit.palette.on_surface_variant);
    toggle_button.draw(canvas, kit.palette, toggle_x, mute_top, reading.muted);
    try kit.drawText(canvas, padding, list_label_top, text_row.height, "Output", kit.palette.on_surface_variant);
    try drawDevices(kit, canvas, reading);
}

fn drawVolume(kit: paint_kit.Kit, canvas: Canvas, reading: *const Reading) !void {
    slider.draw(canvas, kit.palette, padding, slider_top, slider_width, kit.slider_percent orelse sliderPercent(reading));
    var buffer: [audio_state.text_capacity]u8 = undefined;
    const text = if (reading.available) reading.percentText(&buffer) else no_percent;
    const right = padding + content_width;
    try kit.drawTextRight(canvas, right, slider_top, slider.height, text, kit.palette.on_surface);
}

fn drawDevices(kit: paint_kit.Kit, canvas: Canvas, reading: *const Reading) !void {
    for (reading.sinks[0..reading.sink_count], 0..) |*sink, index| {
        const top = list_top + @as(i32, @intCast(index * (list_row.height + list_gap)));
        try list_row.draw(kit, canvas, padding, top, content_width, .{
            .icon = device_icon,
            .text = sink.text(),
            .selected = sink.is_default,
            .hover = kit.hover.of(index),
        });
    }
}

/// The device row under `x`, `y`, which lights up while hovered, or null.
pub fn hoverAt(reading: *const Reading, x: f64, y: f64) ?u8 {
    const index = list_row.indexAt(list_top, list_gap, reading.sink_count, padding, content_width, x, y) orelse return null;
    return @intCast(index);
}

/// The slider's percent as the card shows it, never past 100 % even when
/// PipeWire's volume is boosted.
pub fn shownPercent(reading: *const Reading) u8 {
    return sliderPercent(reading);
}

// The slider stops at 100 % even when PipeWire's volume is boosted past it.
fn sliderPercent(reading: *const Reading) u8 {
    return @intCast(@min(reading.percent, slider.max_percent));
}

/// What a pointer input at `x`, `y` on the card asks for.
pub fn actionAt(input: popout_input.Input, reading: *const Reading, x: f64, y: f64) ?popout_input.Action {
    switch (input) {
        .press => return pressAt(reading, x, y),
        .drag => return dragAt(x, y),
        .scroll => |amount| return scrollAt(reading, amount, x, y),
    }
}

fn pressAt(reading: *const Reading, x: f64, y: f64) ?popout_input.Action {
    if (header_row.hitsClose(padding, header_top, content_width, x, y)) return .close;
    if (slider.hits(padding, slider_top, slider_width, x, y)) return volumeAt(x);
    if (inMuteRow(x, y)) return .toggle_mute;
    const index = list_row.indexAt(list_top, list_gap, reading.sink_count, padding, content_width, x, y) orelse return null;
    if (reading.sinks[index].is_default) return null;
    return .{ .set_default_sink = @intCast(index) };
}

fn dragAt(x: f64, y: f64) ?popout_input.Action {
    const top: f64 = @floatFromInt(slider_top);
    if (y < top - drag_slack or y >= top + slider.height + drag_slack) return null;
    return volumeAt(x);
}

fn scrollAt(reading: *const Reading, amount: f64, x: f64, y: f64) ?popout_input.Action {
    // Anywhere over the volume row, so the thin slider is easy to hit.
    const top: f64 = @floatFromInt(slider_top);
    if (y < top or y >= top + slider.height or x < padding) return null;
    if (!reading.available) return null;
    const percent = slider.stepped(sliderPercent(reading), amount);
    return .{ .set_volume = percent };
}

fn volumeAt(x: f64) popout_input.Action {
    return .{ .set_volume = slider.percentAt(padding, slider_width, x) };
}

fn inMuteRow(x: f64, y: f64) bool {
    const rect = shapes.Rect{ .x = padding, .y = mute_top, .width = content_width, .height = toggle_button.height };
    return paint_kit.rectContains(rect, x, y);
}

fn testReading() Reading {
    var reading = Reading{ .available = true, .percent = 40, .sink_count = 2 };
    reading.sinks[1].is_default = true;
    return reading;
}

test "the slider sets the volume where it is pressed" {
    const reading = testReading();
    const middle: f64 = padding + slider_width / 2;
    const action = actionAt(.press, &reading, middle, slider_top + 5).?;
    try std.testing.expect(action.set_volume > 40 and action.set_volume < 60);
    const far_left = actionAt(.press, &reading, padding, slider_top + 5).?;
    try std.testing.expectEqual(@as(u8, 0), far_left.set_volume);
}

test "a drag follows the pointer a little above or below the slider" {
    const dragged = actionAt(.drag, &testReading(), padding + slider_width, slider_top - 5).?;
    try std.testing.expectEqual(@as(u8, 100), dragged.set_volume);
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.drag, &testReading(), 100, list_top));
}

test "a scroll steps the volume" {
    const reading = testReading();
    const up = actionAt(.{ .scroll = -15 }, &reading, 100, slider_top + 5).?;
    try std.testing.expectEqual(@as(u8, 40 + slider.scroll_step_percent), up.set_volume);
    const down = actionAt(.{ .scroll = 15 }, &reading, 100, slider_top + 5).?;
    try std.testing.expectEqual(@as(u8, 40 - slider.scroll_step_percent), down.set_volume);
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.{ .scroll = 15 }, &reading, 100, list_top));
}

test "the mute row toggles, the list picks a device, the default needs no click" {
    const reading = testReading();
    try std.testing.expectEqual(@as(?popout_input.Action, .toggle_mute), actionAt(.press, &reading, toggle_x, mute_top + 3));
    const first = actionAt(.press, &reading, padding + 10, list_top + 3).?;
    try std.testing.expectEqual(@as(u8, 0), first.set_default_sink);
    const second_top = list_top + list_row.height + list_gap + 3;
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.press, &reading, padding + 10, second_top));
}

test "the close spot closes the card" {
    const spot = header_row.closeSpot(padding, header_top, content_width);
    const action = actionAt(.press, &testReading(), @floatFromInt(spot.x + 2), @floatFromInt(spot.y + 2));
    try std.testing.expectEqual(@as(?popout_input.Action, .close), action);
}
