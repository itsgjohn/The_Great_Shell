// SPDX-License-Identifier: GPL-3.0-or-later
//! The bluetooth popout: a power switch and the paired devices. A click on a
//! device connects it, or disconnects it when it is connected. There is no
//! pairing and no scanning.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;
const bluetooth_state = @import("../bluetooth/bluetooth_state.zig");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("widgets/paint_kit.zig");
const header_row = @import("widgets/header_row.zig");
const list_row = @import("widgets/list_row.zig");
const text_row = @import("widgets/text_row.zig");
const toggle_button = @import("widgets/toggle_button.zig");
const popout_input = @import("popout_input.zig");

const Reading = bluetooth_state.Reading;
const Details = bluetooth_state.Details;
const padding = paint_kit.card_padding;
const gap = paint_kit.row_gap;

/// Size of the card in pixels. The list always has room for every device it
/// can show, so the card does not change size while it is open.
pub const width = 280;
pub const height = padding + header_row.height + gap + toggle_button.height + gap + text_row.height +
    list_height + padding;

/// Space between two rows of the list.
const list_gap = 4;
const list_height = bluetooth_state.listed_count * list_row.height + (bluetooth_state.listed_count - 1) * list_gap;
const title = "Bluetooth";
/// What the list area says when there is no list.
const no_adapter_text = "No bluetooth adapter";
const power_off_text = "Bluetooth is off";
const nothing_paired_text = "No paired devices";
const connected_text = "Connected";

const content_width = width - 2 * padding;
const header_top = padding;
const switch_top = header_top + header_row.height + gap;
const list_label_top = switch_top + toggle_button.height + gap;
const list_top = list_label_top + text_row.height;
const toggle_x = padding + content_width - toggle_button.width;

/// Draws the content onto the card.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, reading: Reading, details: *const Details) !void {
    try header_row.draw(kit, canvas, padding, header_top, content_width, reading.iconName(), title);
    try kit.drawText(canvas, padding, switch_top, toggle_button.height, "Power", kit.palette.on_surface_variant);
    toggle_button.draw(canvas, kit.palette, toggle_x, switch_top, details.powered);
    try kit.drawText(canvas, padding, list_label_top, text_row.height, "Devices", kit.palette.on_surface_variant);
    if (listNote(details)) |note| return kit.drawText(canvas, padding, list_top, list_row.height, note, kit.palette.on_surface_variant);
    for (details.list(), 0..) |*device, index| {
        try list_row.draw(kit, canvas, padding, rowTop(index), content_width, deviceRow(device, kit.hover.of(index)));
    }
}

/// The list row for `device`; the control centre lists the same rows.
pub fn deviceRow(device: *const bluetooth_state.Device, hover: f32) list_row.Row {
    return .{
        .icon = device.kind.iconName(),
        .text = device.name(),
        .trailing = if (device.connected) connected_text else "",
        .selected = device.connected,
        .hover = hover,
    };
}

/// Why the list is empty, or null when it has rows to show.
pub fn listNote(details: *const Details) ?[]const u8 {
    if (!details.available) return no_adapter_text;
    if (!details.powered) return power_off_text;
    if (details.count == 0) return nothing_paired_text;
    return null;
}

fn rowTop(index: usize) i32 {
    return list_top + @as(i32, @intCast(index * (list_row.height + list_gap)));
}

/// What a pointer input at `x`, `y` on the card asks for.
pub fn actionAt(input: popout_input.Input, details: *const Details, x: f64, y: f64) ?popout_input.Action {
    if (input != .press) return null;
    if (header_row.hitsClose(padding, header_top, content_width, x, y)) return .close;
    if (inSwitchRow(x, y)) return if (details.available) .{ .set_bluetooth_power = !details.powered } else null;
    if (!details.powered) return null;
    const index = list_row.indexAt(list_top, list_gap, details.count, padding, content_width, x, y) orelse return null;
    return .{ .toggle_bluetooth_device = @intCast(index) };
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
    var details = Details{ .available = true, .powered = true, .count = 2 };
    details.devices[0].connected = true;
    return details;
}

test "the switch row turns the adapter the other way" {
    const details = testDetails();
    try std.testing.expectEqual(@as(?popout_input.Action, .{ .set_bluetooth_power = false }), actionAt(.press, &details, toggle_x, switch_top + 3));
    var off = details;
    off.powered = false;
    try std.testing.expectEqual(@as(?popout_input.Action, .{ .set_bluetooth_power = true }), actionAt(.press, &off, toggle_x, switch_top + 3));
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.press, &Details{}, toggle_x, switch_top + 3));
}

test "a click on a device row toggles it, empty rows do nothing" {
    const details = testDetails();
    try std.testing.expectEqual(@as(?popout_input.Action, .{ .toggle_bluetooth_device = 0 }), actionAt(.press, &details, padding + 10, rowTop(0) + 3));
    try std.testing.expectEqual(@as(?popout_input.Action, .{ .toggle_bluetooth_device = 1 }), actionAt(.press, &details, padding + 10, rowTop(1) + 3));
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.press, &details, padding + 10, rowTop(2) + 3));
    var off = details;
    off.powered = false;
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.press, &off, padding + 10, rowTop(0) + 3));
}

test "the close spot closes and scrolling does nothing" {
    const spot = header_row.closeSpot(padding, header_top, content_width);
    const spot_x: f64 = @floatFromInt(spot.x + 2);
    const spot_y: f64 = @floatFromInt(spot.y + 2);
    try std.testing.expectEqual(@as(?popout_input.Action, .close), actionAt(.press, &testDetails(), spot_x, spot_y));
    try std.testing.expectEqual(@as(?popout_input.Action, null), actionAt(.{ .scroll = 1 }, &testDetails(), spot_x, spot_y));
}

test "the list says why it is empty" {
    try std.testing.expectEqualStrings(no_adapter_text, listNote(&Details{}).?);
    try std.testing.expectEqualStrings(power_off_text, listNote(&Details{ .available = true }).?);
    try std.testing.expectEqualStrings(nothing_paired_text, listNote(&Details{ .available = true, .powered = true }).?);
    try std.testing.expect(listNote(&testDetails()) == null);
}
