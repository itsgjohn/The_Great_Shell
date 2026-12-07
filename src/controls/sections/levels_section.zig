// SPDX-License-Identifier: GPL-3.0-or-later
//! The levels section: a row for the output volume (a mute button and a
//! slider) and one for the screen brightness (a slider). A row whose thing
//! is not there (no sound server, no backlight) is left out. A click on a
//! slider sets the value under the pointer; Left and Right step it.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const paint_kit = @import("../../popout/widgets/paint_kit.zig");
const slider = @import("../../popout/widgets/slider.zig");
const Data = @import("../panel_data.zig").Data;
const section_title = @import("section_title.zig");
const focus_ring = @import("focus_ring.zig");
const pointed = @import("pointed.zig");

const Rect = shapes.Rect;

/// Height of one row.
const row_height = 32;
/// Space between the two rows.
const row_gap = 6;
/// The mute button and the brightness icon are this wide.
const icon_side = 32;
/// Room for the percent text on the right, such as `100%`.
const percent_width = 48;
const percent_capacity = 8;
const mute_radius = 8;
const brightness_icon = "brightness_medium";

/// The controls of the section, in focus order.
const Item = enum { mute, volume, brightness };

const Shown = struct {
    items: [3]Item = undefined,
    len: usize = 0,

    fn add(self: *Shown, item: Item) void {
        self.items[self.len] = item;
        self.len += 1;
    }

    fn slice(self: *const Shown) []const Item {
        return self.items[0..self.len];
    }
};

fn shown(data: *const Data) Shown {
    var result = Shown{};
    if (data.audio.available) {
        result.add(.mute);
        result.add(.volume);
    }
    if (data.brightness != null) result.add(.brightness);
    return result;
}

fn rowCount(data: *const Data) u32 {
    var rows: u32 = 0;
    if (data.audio.available) rows += 1;
    if (data.brightness != null) rows += 1;
    return rows;
}

/// Height of the section; 0 with no row to show.
pub fn height(data: *const Data) u32 {
    const rows = rowCount(data);
    if (rows == 0) return 0;
    return section_title.height + rows * row_height + (rows - 1) * row_gap;
}

/// How many controls take the keyboard focus.
pub fn focusCount(data: *const Data) u8 {
    return @intCast(shown(data).len);
}

// The top of the volume row, or of the brightness row when it comes first.
fn rowTop(area: Rect, item: Item, data: *const Data) i32 {
    const first = area.y + section_title.height;
    if (item == .brightness and data.audio.available) return first + row_height + row_gap;
    return first;
}

fn muteArea(area: Rect, data: *const Data) Rect {
    return .{ .x = area.x, .y = rowTop(area, .volume, data), .width = icon_side, .height = row_height };
}

fn sliderArea(area: Rect, item: Item, data: *const Data) Rect {
    const left = icon_side + paint_kit.icon_gap;
    return .{
        .x = area.x + left,
        .y = rowTop(area, item, data) + (row_height - slider.height) / 2,
        .width = area.width -| (left + paint_kit.icon_gap + percent_width),
        .height = slider.height,
    };
}

fn levelOf(item: Item, data: *const Data) u8 {
    return switch (item) {
        .mute => 0,
        .volume => @intCast(@min(data.audio.percent, slider.max_percent)),
        .brightness => data.brightness orelse 0,
    };
}

/// The control under `x`, `y`, or null. A slider also says the value the
/// column stands for.
pub fn controlAt(area: Rect, data: *const Data, x: f64, y: f64) ?pointed.Pointed {
    const items = shown(data);
    for (items.slice(), 0..) |item, index| {
        const hit_area = switch (item) {
            .mute => muteArea(area, data),
            .volume, .brightness => rowSliderHit(area, item, data),
        };
        if (!paint_kit.rectContains(hit_area, x, y)) continue;
        const percent: ?u8 = if (item == .mute) null else slider.percentAt(sliderArea(area, item, data).x, sliderArea(area, item, data).width, x);
        return .{ .index = @intCast(index), .percent = percent };
    }
    return null;
}

// The whole row height counts as the slider, so a click near it works.
fn rowSliderHit(area: Rect, item: Item, data: *const Data) Rect {
    const track = sliderArea(area, item, data);
    return .{ .x = track.x, .y = rowTop(area, item, data), .width = track.width, .height = row_height };
}

/// What using control `index` asks for; `percent` is the slider value a
/// click stands for.
pub fn activate(data: *const Data, index: u8, percent: ?u8) pointed.Activation {
    const items = shown(data);
    if (index >= items.len) return .none;
    return switch (items.items[index]) {
        .mute => .{ .action = .toggle_mute },
        .volume => if (percent) |value| .{ .action = .{ .set_volume = value } } else .none,
        .brightness => if (percent) |value| .{ .action = .{ .set_brightness = value } } else .none,
    };
}

/// What stepping control `index` up (`forward`) or down asks for; null for
/// a control that is not a slider.
pub fn step(data: *const Data, index: u8, forward: bool) ?pointed.Activation {
    const items = shown(data);
    if (index >= items.len) return null;
    const item = items.items[index];
    if (item == .mute) return null;
    const current = levelOf(item, data);
    const next = if (forward) @min(current +| slider.scroll_step_percent, slider.max_percent) else current -| slider.scroll_step_percent;
    return activate(data, index, next);
}

/// Draws the section in `area`.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, area: Rect, data: *const Data, focused: ?u8, hovered: ?u8) !void {
    try section_title.draw(kit, canvas, area, .levels);
    const items = shown(data);
    for (items.slice(), 0..) |item, index| {
        const index_number: u8 = @intCast(index);
        const is_focused = focused == index_number;
        const lit = hovered == index_number;
        switch (item) {
            .mute => try drawMute(kit, canvas, area, data, is_focused, lit),
            .volume, .brightness => try drawSlider(kit, canvas, area, item, data, is_focused),
        }
    }
}

fn drawMute(kit: paint_kit.Kit, canvas: Canvas, area: Rect, data: *const Data, focused: bool, lit: bool) !void {
    const spot = muteArea(area, data);
    if (focused) focus_ring.drawAroundRect(canvas, spot, mute_radius, kit.palette.primary);
    const base = kit.palette.surface_container_high;
    shapes.fillRoundedRect(canvas, spot, mute_radius, paint_kit.lifted(base, kit.palette.on_surface, if (lit) 1 else 0));
    const icons = kit.icons orelse return;
    const icon_width: i32 = @intCast(try icons.width(data.audio.iconName()));
    const icon_x = spot.x + @divTrunc(@as(i32, icon_side) - icon_width, 2);
    _ = try paint_kit.Kit.drawIcon(canvas, icons, icon_x, spot.y, row_height, data.audio.iconName(), kit.palette.on_surface);
}

fn drawSlider(kit: paint_kit.Kit, canvas: Canvas, area: Rect, item: Item, data: *const Data, focused: bool) !void {
    const track = sliderArea(area, item, data);
    const top = rowTop(area, item, data);
    if (item == .brightness) {
        const icon_width: i32 = if (kit.icons) |icons| @intCast(try icons.width(brightness_icon)) else 0;
        const icon_x = area.x + @divTrunc(@as(i32, icon_side) - icon_width, 2);
        _ = try paint_kit.Kit.drawIcon(canvas, kit.icons, icon_x, top, row_height, brightness_icon, kit.palette.on_surface_variant);
    }
    if (focused) focus_ring.drawAroundRect(canvas, .{ .x = track.x, .y = track.y, .width = track.width, .height = track.height }, track.height / 2, kit.palette.primary);
    const level = levelOf(item, data);
    slider.draw(canvas, kit.palette, track.x, track.y, track.width, level);
    var buffer: [percent_capacity]u8 = undefined;
    // `100%` is the longest text, which the buffer holds.
    const text = std.fmt.bufPrint(&buffer, "{d}%", .{level}) catch unreachable;
    try kit.drawTextRight(canvas, area.x + @as(i32, @intCast(area.width)), top, row_height, text, kit.palette.on_surface_variant);
}

const testing = std.testing;

test "a row is left out when its thing is missing" {
    var data = Data{};
    try testing.expectEqual(@as(u32, 0), height(&data));
    data.brightness = 50;
    try testing.expectEqual(@as(u32, section_title.height + row_height), height(&data));
    try testing.expectEqual(@as(u8, 1), focusCount(&data));
    data.audio.available = true;
    try testing.expectEqual(@as(u32, section_title.height + 2 * row_height + row_gap), height(&data));
    try testing.expectEqual(@as(u8, 3), focusCount(&data));
}

test "a click on the volume slider says the value, on the button it mutes" {
    var data = Data{};
    data.audio = .{ .available = true, .percent = 30 };
    const area = Rect{ .x = 16, .y = 16, .width = 348, .height = 100 };
    const track = sliderArea(area, .volume, &data);
    const middle = controlAt(area, &data, @floatFromInt(track.x + @as(i32, @intCast(track.width / 2))), @floatFromInt(track.y + 2)).?;
    try testing.expectEqual(@as(u8, 1), middle.index);
    try testing.expect(middle.percent.? >= 45 and middle.percent.? <= 55);
    const spot = muteArea(area, &data);
    const mute = controlAt(area, &data, @floatFromInt(spot.x + 2), @floatFromInt(spot.y + 2)).?;
    try testing.expectEqual(pointed.Activation{ .action = .toggle_mute }, activate(&data, mute.index, mute.percent));
    try testing.expectEqual(pointed.Activation{ .action = .{ .set_volume = 40 } }, activate(&data, 1, 40));
}

test "the arrow keys step a slider by the scroll step and skip the button" {
    var data = Data{};
    data.audio = .{ .available = true, .percent = 30 };
    data.brightness = 100;
    try testing.expect(step(&data, 0, true) == null);
    try testing.expectEqual(@as(?pointed.Activation, .{ .action = .{ .set_volume = 35 } }), step(&data, 1, true));
    try testing.expectEqual(@as(?pointed.Activation, .{ .action = .{ .set_brightness = 100 } }), step(&data, 2, true));
    try testing.expectEqual(@as(?pointed.Activation, .{ .action = .{ .set_brightness = 95 } }), step(&data, 2, false));
}

test "brightness alone sits on the first row" {
    var data = Data{};
    data.brightness = 20;
    const area = Rect{ .x = 0, .y = 0, .width = 300, .height = 100 };
    try testing.expectEqual(@as(i32, section_title.height), rowTop(area, .brightness, &data));
}
