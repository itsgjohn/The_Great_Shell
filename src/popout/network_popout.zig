// SPDX-License-Identifier: GPL-3.0-or-later
//! The network popout: how the machine is connected, a switch for the wifi
//! radio, and the access points in range. A click on one joins it when a
//! saved connection for it exists; there is no password entry.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;
const network_state = @import("../network/network_state.zig");
const wifi_state = @import("../network/wifi_state.zig");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("widgets/paint_kit.zig");
const header_row = @import("widgets/header_row.zig");
const list_row = @import("widgets/list_row.zig");
const text_row = @import("widgets/text_row.zig");
const toggle_button = @import("widgets/toggle_button.zig");
const popout_input = @import("popout_input.zig");

const Reading = network_state.Reading;
const Details = wifi_state.Details;
const padding = paint_kit.card_padding;
const gap = paint_kit.row_gap;

/// Size of the card in pixels. The list always has room for every access
/// point it can show, so the card does not change size while it is open.
pub const width = 300;
pub const height = padding + header_row.height + gap + toggle_button.height + gap + text_row.height +
    list_height + padding;

/// Space between two rows of the list.
const list_gap = 4;
const list_height = wifi_state.listed_count * list_row.height + (wifi_state.listed_count - 1) * list_gap;
/// The icon that marks a network with a password.
const lock_icon = "lock";
/// The header's text when no connection has a name to show.
const offline_title = "Offline";
const wired_title = "Wired";
const wifi_title = "Wi-Fi";
/// What the list area says when there is no list.
const no_device_text = "No wifi device";
const radio_off_text = "Wifi is off";
const nothing_found_text = "No networks found";
/// Room for a strength such as `100%`.
pub const percent_capacity = 8;

const content_width = width - 2 * padding;
const header_top = padding;
const switch_top = header_top + header_row.height + gap;
const list_label_top = switch_top + toggle_button.height + gap;
const list_top = list_label_top + text_row.height;
const toggle_x = padding + content_width - toggle_button.width;

/// Draws the content onto the card.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, reading: Reading, details: *const Details) !void {
    try header_row.draw(kit, canvas, padding, header_top, content_width, reading.iconName(), title(reading, details));
    try kit.drawText(canvas, padding, switch_top, toggle_button.height, "Wi-Fi", kit.palette.on_surface_variant);
    toggle_button.draw(canvas, kit.palette, toggle_x, switch_top, details.enabled);
    try kit.drawText(canvas, padding, list_label_top, text_row.height, "Networks", kit.palette.on_surface_variant);
    if (listNote(details)) |note| return kit.drawText(canvas, padding, list_top, list_row.height, note, kit.palette.on_surface_variant);
    for (details.list(), 0..) |*access_point, index| {
        try drawAccessPoint(kit, canvas, rowTop(index), access_point, kit.hover.of(index));
    }
}

/// The connected network's name, else how the machine is connected.
pub fn title(reading: Reading, details: *const Details) []const u8 {
    for (details.list()) |*access_point| {
        if (access_point.active and reading.kind == .wifi) return access_point.ssid();
    }
    return switch (reading.kind) {
        .offline => offline_title,
        .ethernet => wired_title,
        .wifi => wifi_title,
    };
}

/// Why the list is empty, or null when it has rows to show.
pub fn listNote(details: *const Details) ?[]const u8 {
    if (!details.available) return no_device_text;
    if (!details.enabled) return radio_off_text;
    if (details.count == 0) return nothing_found_text;
    return null;
}

fn drawAccessPoint(kit: paint_kit.Kit, canvas: Canvas, top: i32, access_point: *const wifi_state.AccessPoint, hover: f32) !void {
    var buffer: [percent_capacity]u8 = undefined;
    try list_row.draw(kit, canvas, padding, top, content_width, accessPointRow(access_point, hover, &buffer));
}

/// The list row for `access_point`; its strength text lives in `buffer`,
/// which must outlive the row. The control centre lists the same rows.
pub fn accessPointRow(access_point: *const wifi_state.AccessPoint, hover: f32, buffer: *[percent_capacity]u8) list_row.Row {
    // The buffer holds up to `100%`, so this never runs out of room.
    const percent = std.fmt.bufPrint(buffer, "{d}%", .{access_point.strength}) catch unreachable;
    return .{
        .icon = access_point.iconName(),
        .text = access_point.ssid(),
        .trailing = percent,
        .trailing_icon = if (access_point.secured) lock_icon else "",
        .selected = access_point.active,
        .hover = hover,
    };
}

fn rowTop(index: usize) i32 {
    return list_top + @as(i32, @intCast(index * (list_row.height + list_gap)));
}

/// What a pointer input at `x`, `y` on the card asks for.
pub fn actionAt(input: popout_input.Input, details: *const Details, x: f64, y: f64) ?popout_input.Action {
    if (input != .press) return null;
    if (header_row.hitsClose(padding, header_top, content_width, x, y)) return .close;
    if (inSwitchRow(x, y)) return if (details.available) .{ .set_wifi = !details.enabled } else null;
    const index = list_row.indexAt(list_top, list_gap, details.count, padding, content_width, x, y) orelse return null;
    if (details.access_points[index].active) return null;
    return .{ .join_access_point = @intCast(index) };
}

/// The list row under `x`, `y`, which lights up while hovered, or null.
pub fn hoverAt(details: *const Details, x: f64, y: f64) ?u8 {
    if (listNote(details) != null) return null;
    const index = list_row.indexAt(list_top, list_gap, details.count, padding, content_width, x, y) orelse return null;
    return @intCast(index);
}

fn inSwitchRow(x: f64, y: f64) bool {
    const rect = shapes.Rect{ .x = padding, .y = switch_top, .width = content_width, .height = toggle_button.height };
    return paint_kit.rectContains(rect, x, y);
}

fn testDetails() Details {
    var details = Details{ .available = true, .enabled = true, .count = 2 };
    details.access_points[0].active = true;
    return details;
}

test "the switch row turns the radio the other way" {
    const details = testDetails();
    try std.testing.expectEqual(@as(?popout_input.Action, .{ .set_wifi = false }), actionAt(.press, &details, toggle_x, switch_top + 3));
    var off = details;
    off.enabled = false;
    try std.testing.expectEqual(@as(?popout_input.Action, .{ .set_wifi = true }), actionAt(.press, &off, toggle_x, switch_top + 3));
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.press, &Details{}, toggle_x, switch_top + 3));
}

test "a click on a row joins it, the connected one needs no click" {
    const details = testDetails();
    const second_top = rowTop(1) + 3;
    try std.testing.expectEqual(@as(?popout_input.Action, .{ .join_access_point = 1 }), actionAt(.press, &details, padding + 10, second_top));
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.press, &details, padding + 10, rowTop(0) + 3));
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.press, &details, padding + 10, rowTop(2) + 3));
}

test "the close spot closes and scrolling does nothing" {
    const spot = header_row.closeSpot(padding, header_top, content_width);
    const spot_x: f64 = @floatFromInt(spot.x + 2);
    const spot_y: f64 = @floatFromInt(spot.y + 2);
    try std.testing.expectEqual(@as(?popout_input.Action, .close), actionAt(.press, &testDetails(), spot_x, spot_y));
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.{ .scroll = 1 }, &testDetails(), spot_x, spot_y));
}

test "the title names the connected network or the kind of link" {
    var details = testDetails();
    details.access_points[0].setSsid("Home");
    try std.testing.expectEqualStrings("Home", title(.{ .kind = .wifi, .strength = 80 }, &details));
    try std.testing.expectEqualStrings(wired_title, title(.{ .kind = .ethernet }, &details));
    try std.testing.expectEqualStrings(offline_title, title(.{}, &Details{}));
}

test "the list says why it is empty" {
    try std.testing.expectEqualStrings(no_device_text, listNote(&Details{}).?);
    try std.testing.expectEqualStrings(radio_off_text, listNote(&Details{ .available = true }).?);
    try std.testing.expectEqualStrings(nothing_found_text, listNote(&Details{ .available = true, .enabled = true }).?);
    try std.testing.expect(listNote(&testDetails()) == null);
}
