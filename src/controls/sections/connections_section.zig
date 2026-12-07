// SPDX-License-Identifier: GPL-3.0-or-later
//! The connections section: a Wi-Fi row (what the machine is connected to)
//! and a Bluetooth row (how many devices are connected). A click on a row
//! folds open the same list the bar's popout has (access points, paired
//! devices), drawn with the popout's own row builders; a click on a listed
//! row joins the network or connects the device. One list is open at a time.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const paint_kit = @import("../../popout/widgets/paint_kit.zig");
const list_row = @import("../../popout/widgets/list_row.zig");
const network_popout = @import("../../popout/network_popout.zig");
const bluetooth_popout = @import("../../popout/bluetooth_popout.zig");
const bluetooth_state = @import("../../bluetooth/bluetooth_state.zig");
const wifi_state = @import("../../network/wifi_state.zig");
const Data = @import("../panel_data.zig").Data;
const section_title = @import("section_title.zig");
const focus_ring = @import("focus_ring.zig");
const pointed = @import("pointed.zig");

const Rect = shapes.Rect;
pub const Expanded = pointed.Expanded;

/// Space between two rows.
const row_gap = 4;
/// How far a listed row is pulled in, to show it belongs to the row above.
const list_indent = 12;
const row_radius = 8;
const open_icon = "expand_less";
const closed_icon = "expand_more";
const bluetooth_title = "Bluetooth";
const most_items = 2 + wifi_state.listed_count + bluetooth_state.listed_count;

/// One placed control.
const Kind = union(enum) {
    wifi_row,
    bluetooth_row,
    access_point: u8,
    device: u8,
};

const Placed = struct { kind: Kind, top: u32, height: u32 = list_row.height };

/// The controls from the section's title down, in focus order, and the
/// height the section takes. A list that cannot show rows (no adapter, off)
/// keeps a one-row note, which is not a control.
const Plan = struct {
    items: [most_items]Placed = undefined,
    len: usize = 0,
    height: u32 = section_title.height,
    /// Where the note of an empty open list goes; null without one.
    note_top: ?u32 = null,

    fn slice(self: *const Plan) []const Placed {
        return self.items[0..self.len];
    }

    fn add(self: *Plan, kind: Kind) void {
        self.items[self.len] = .{ .kind = kind, .top = self.height };
        self.len += 1;
        self.height += list_row.height + row_gap;
    }

    // Space for a note where a list has no rows.
    fn addNote(self: *Plan) void {
        self.note_top = self.height;
        self.height += list_row.height + row_gap;
    }
};

fn plan(data: *const Data, expanded: ?Expanded) Plan {
    var result = Plan{};
    result.add(.wifi_row);
    if (expanded == .wifi) addWifiList(&result, data);
    result.add(.bluetooth_row);
    if (expanded == .bluetooth) addDeviceList(&result, data);
    // The last row has no gap after it.
    result.height -= row_gap;
    return result;
}

fn addWifiList(result: *Plan, data: *const Data) void {
    if (network_popout.listNote(&data.wifi) != null) return result.addNote();
    for (0..data.wifi.count) |index| result.add(.{ .access_point = @intCast(index) });
}

fn addDeviceList(result: *Plan, data: *const Data) void {
    if (bluetooth_popout.listNote(&data.bluetooth_details) != null) return result.addNote();
    for (0..data.bluetooth_details.count) |index| result.add(.{ .device = @intCast(index) });
}

/// Height of the section.
pub fn height(data: *const Data, expanded: ?Expanded) u32 {
    return plan(data, expanded).height;
}

/// How many controls take the keyboard focus.
pub fn focusCount(data: *const Data, expanded: ?Expanded) u8 {
    return @intCast(plan(data, expanded).len);
}

fn isListed(kind: Kind) bool {
    return kind == .access_point or kind == .device;
}

fn placedArea(area: Rect, placed: Placed) Rect {
    const indent: u32 = if (isListed(placed.kind)) list_indent else 0;
    return .{
        .x = area.x + @as(i32, @intCast(indent)),
        .y = area.y + @as(i32, @intCast(placed.top)),
        .width = area.width - indent,
        .height = placed.height,
    };
}

/// The control under `x`, `y`, or null.
pub fn controlAt(area: Rect, data: *const Data, expanded: ?Expanded, x: f64, y: f64) ?pointed.Pointed {
    const layout = plan(data, expanded);
    for (layout.slice(), 0..) |placed, index| {
        if (paint_kit.rectContains(placedArea(area, placed), x, y)) return .{ .index = @intCast(index) };
    }
    return null;
}

/// What using control `index` asks for.
pub fn activate(data: *const Data, expanded: ?Expanded, index: u8) pointed.Activation {
    const layout = plan(data, expanded);
    if (index >= layout.len) return .none;
    return switch (layout.items[index].kind) {
        .wifi_row => .{ .expand = .wifi },
        .bluetooth_row => .{ .expand = .bluetooth },
        .access_point => |number| joinOrNothing(data, number),
        .device => |number| .{ .action = .{ .toggle_bluetooth_device = number } },
    };
}

// The connected network needs no click, as in the popout.
fn joinOrNothing(data: *const Data, number: u8) pointed.Activation {
    if (data.wifi.access_points[number].active) return .none;
    return .{ .action = .{ .join_access_point = number } };
}

/// Draws the section in `area`.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, area: Rect, data: *const Data, expanded: ?Expanded, focused: ?u8, hovered: ?u8) !void {
    try section_title.draw(kit, canvas, area, .connections);
    const layout = plan(data, expanded);
    for (layout.slice(), 0..) |placed, index| {
        const spot = placedArea(area, placed);
        const number: u8 = @intCast(index);
        if (focused == number) focus_ring.drawAroundRect(canvas, spot, row_radius, kit.palette.primary);
        const lit: f32 = if (hovered == number) 1 else 0;
        try drawPlaced(kit, canvas, spot, placed.kind, data, expanded, lit);
    }
    try drawNote(kit, canvas, area, data, expanded, layout);
}

fn drawPlaced(kit: paint_kit.Kit, canvas: Canvas, spot: Rect, kind: Kind, data: *const Data, expanded: ?Expanded, lit: f32) !void {
    const width = spot.width;
    switch (kind) {
        .wifi_row => try list_row.draw(kit, canvas, spot.x, spot.y, width, .{
            .icon = data.network.iconName(),
            .text = network_popout.title(data.network, &data.wifi),
            .trailing_icon = if (expanded == .wifi) open_icon else closed_icon,
            .hover = lit,
        }),
        .bluetooth_row => {
            var buffer: [bluetooth_state.text_capacity]u8 = undefined;
            try list_row.draw(kit, canvas, spot.x, spot.y, width, .{
                .icon = data.bluetooth.iconName(),
                .text = bluetooth_title,
                .trailing = data.bluetooth.text(&buffer),
                .trailing_icon = if (expanded == .bluetooth) open_icon else closed_icon,
                .hover = lit,
            });
        },
        .access_point => |number| {
            var buffer: [network_popout.percent_capacity]u8 = undefined;
            try list_row.draw(kit, canvas, spot.x, spot.y, width, network_popout.accessPointRow(&data.wifi.access_points[number], lit, &buffer));
        },
        .device => |number| try list_row.draw(kit, canvas, spot.x, spot.y, width, bluetooth_popout.deviceRow(&data.bluetooth_details.devices[number], lit)),
    }
}

// Says why an open list is empty, in the room the plan kept for it.
fn drawNote(kit: paint_kit.Kit, canvas: Canvas, area: Rect, data: *const Data, expanded: ?Expanded, layout: Plan) !void {
    const open = expanded orelse return;
    const top = layout.note_top orelse return;
    const note = switch (open) {
        .wifi => network_popout.listNote(&data.wifi),
        .bluetooth => bluetooth_popout.listNote(&data.bluetooth_details),
    } orelse return;
    try kit.drawText(canvas, area.x + list_indent, area.y + @as(i32, @intCast(top)), list_row.height, note, kit.palette.on_surface_variant);
}

const testing = std.testing;

fn dataWithPoints() Data {
    var data = Data{};
    data.wifi = .{ .available = true, .enabled = true, .count = 2 };
    data.wifi.access_points[0].active = true;
    data.bluetooth_details = .{ .available = true, .powered = true, .count = 1 };
    return data;
}

test "shut, the section is two rows; open, the list adds its rows" {
    const data = dataWithPoints();
    const shut = section_title.height + 2 * list_row.height + row_gap;
    try testing.expectEqual(@as(u32, shut), height(&data, null));
    try testing.expectEqual(@as(u8, 2), focusCount(&data, null));
    try testing.expectEqual(@as(u32, shut + 2 * (list_row.height + row_gap)), height(&data, .wifi));
    try testing.expectEqual(@as(u8, 4), focusCount(&data, .wifi));
    try testing.expectEqual(@as(u8, 3), focusCount(&data, .bluetooth));
}

test "a list that cannot show rows still keeps room for its note" {
    const data = Data{};
    try testing.expectEqual(@as(u32, section_title.height + 3 * list_row.height + 2 * row_gap), height(&data, .wifi));
    try testing.expectEqual(@as(u8, 2), focusCount(&data, .wifi));
}

test "a row folds its list, a listed row joins or connects" {
    const data = dataWithPoints();
    try testing.expectEqual(pointed.Activation{ .expand = .wifi }, activate(&data, .wifi, 0));
    try testing.expectEqual(pointed.Activation.none, activate(&data, .wifi, 1));
    try testing.expectEqual(pointed.Activation{ .action = .{ .join_access_point = 1 } }, activate(&data, .wifi, 2));
    try testing.expectEqual(pointed.Activation{ .expand = .bluetooth }, activate(&data, .wifi, 3));
    try testing.expectEqual(pointed.Activation{ .action = .{ .toggle_bluetooth_device = 0 } }, activate(&data, .bluetooth, 2));
    try testing.expectEqual(pointed.Activation.none, activate(&data, null, 9));
}

test "the pointer finds a listed row below its parent" {
    const data = dataWithPoints();
    const area = Rect{ .x = 16, .y = 16, .width = 348, .height = 300 };
    const second = placedArea(area, plan(&data, .wifi).items[2]);
    const found = controlAt(area, &data, .wifi, @floatFromInt(second.x + 4), @floatFromInt(second.y + 4));
    try testing.expectEqual(@as(?pointed.Pointed, .{ .index = 2 }), found);
}
