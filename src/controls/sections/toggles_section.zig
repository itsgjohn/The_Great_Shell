// SPDX-License-Identifier: GPL-3.0-or-later
//! The quick toggles section: Wi-Fi, Bluetooth, Do Not Disturb and idle
//! inhibit as tiles two to a row, in the configured order. A tile in the
//! primary colour is on; a dim one cannot be used now (no wifi device, no
//! adapter, notifications off). Idle inhibit is left out when the
//! compositor cannot do it.

const std = @import("std");
const schema = @import("../../config/schema.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const paint_kit = @import("../../popout/widgets/paint_kit.zig");
const Data = @import("../panel_data.zig").Data;
const section_title = @import("section_title.zig");
const focus_ring = @import("focus_ring.zig");
const pointed = @import("pointed.zig");

const Rect = shapes.Rect;
const Toggle = schema.QuickToggle;
const toggle_count = @typeInfo(Toggle).@"enum".field_names.len;

/// Height of one tile.
const tile_height = 44;
/// Space between tiles.
const tile_gap = 8;
const tiles_per_row = 2;
const tile_radius = 12;
/// Space inside a tile, left and right.
const tile_padding = 12;

/// The toggles shown, in the configured order.
pub const Shown = struct {
    items: [toggle_count]Toggle = undefined,
    len: usize = 0,

    /// The toggles shown.
    pub fn slice(self: *const Shown) []const Toggle {
        return self.items[0..self.len];
    }
};

/// The toggles of `configured` that can be shown now.
pub fn shown(configured: *const schema.ToggleList, data: *const Data) Shown {
    var result = Shown{};
    for (configured.slice()) |toggle| {
        if (toggle == .idle_inhibit and !data.idle_inhibit_available) continue;
        result.items[result.len] = toggle;
        result.len += 1;
    }
    return result;
}

/// Height of the section; 0 with no tile to show.
pub fn height(configured: *const schema.ToggleList, data: *const Data) u32 {
    const count = shown(configured, data).len;
    if (count == 0) return 0;
    const rows: u32 = @intCast((count + tiles_per_row - 1) / tiles_per_row);
    return section_title.height + rows * tile_height + (rows - 1) * tile_gap;
}

/// How many tiles take the keyboard focus.
pub fn focusCount(configured: *const schema.ToggleList, data: *const Data) u8 {
    return @intCast(shown(configured, data).len);
}

fn tileArea(area: Rect, index: usize) Rect {
    const tile_width = (area.width - (tiles_per_row - 1) * tile_gap) / tiles_per_row;
    const column: i32 = @intCast(index % tiles_per_row);
    const row: i32 = @intCast(index / tiles_per_row);
    return .{
        .x = area.x + column * @as(i32, @intCast(tile_width + tile_gap)),
        .y = area.y + section_title.height + row * (tile_height + tile_gap),
        .width = tile_width,
        .height = tile_height,
    };
}

/// The tile under `x`, `y`, or null.
pub fn controlAt(area: Rect, configured: *const schema.ToggleList, data: *const Data, x: f64, y: f64) ?pointed.Pointed {
    for (0..shown(configured, data).len) |index| {
        if (paint_kit.rectContains(tileArea(area, index), x, y)) return .{ .index = @intCast(index) };
    }
    return null;
}

/// True when the toggle can be used now.
fn isUsable(toggle: Toggle, data: *const Data) bool {
    return switch (toggle) {
        .wifi => data.wifi.available,
        .bluetooth => data.bluetooth_details.available,
        .dnd => data.notifications.enabled,
        .idle_inhibit => data.idle_inhibit_available,
    };
}

fn isOn(toggle: Toggle, data: *const Data) bool {
    return switch (toggle) {
        .wifi => data.wifi.enabled,
        .bluetooth => data.bluetooth_details.powered,
        .dnd => data.notifications.dnd,
        .idle_inhibit => data.idle_inhibit_on,
    };
}

fn labelOf(toggle: Toggle) []const u8 {
    return switch (toggle) {
        .wifi => "Wi-Fi",
        .bluetooth => "Bluetooth",
        .dnd => "Do not disturb",
        .idle_inhibit => "Caffeine",
    };
}

fn iconOf(toggle: Toggle, on: bool) []const u8 {
    return switch (toggle) {
        .wifi => if (on) "wifi" else "wifi_off",
        .bluetooth => if (on) "bluetooth" else "bluetooth_disabled",
        .dnd => if (on) "notifications_off" else "notifications",
        .idle_inhibit => "local_cafe",
    };
}

/// What using tile `index` asks for.
pub fn activate(configured: *const schema.ToggleList, data: *const Data, index: u8) pointed.Activation {
    const tiles = shown(configured, data);
    if (index >= tiles.len) return .none;
    const toggle = tiles.items[index];
    if (!isUsable(toggle, data)) return .none;
    const turned_on = !isOn(toggle, data);
    return .{ .action = switch (toggle) {
        .wifi => .{ .set_wifi = turned_on },
        .bluetooth => .{ .set_bluetooth = turned_on },
        .dnd => .{ .set_dnd = turned_on },
        .idle_inhibit => .{ .set_idle_inhibit = turned_on },
    } };
}

/// Draws the section in `area`.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, area: Rect, configured: *const schema.ToggleList, data: *const Data, focused: ?u8, hovered: ?u8) !void {
    try section_title.draw(kit, canvas, area, .toggles);
    const tiles = shown(configured, data);
    for (tiles.slice(), 0..) |toggle, index| {
        const spot = tileArea(area, index);
        const number: u8 = @intCast(index);
        if (focused == number) focus_ring.drawAroundRect(canvas, spot, tile_radius, kit.palette.primary);
        const lit: f32 = if (hovered == number) 1 else 0;
        try drawTile(kit, canvas, spot, toggle, data, lit);
    }
}

fn drawTile(kit: paint_kit.Kit, canvas: Canvas, spot: Rect, toggle: Toggle, data: *const Data, lit: f32) !void {
    const palette = kit.palette;
    const on = isOn(toggle, data);
    const usable = isUsable(toggle, data);
    const base = if (on) palette.primary else palette.surface_container_high;
    shapes.fillRoundedRect(canvas, spot, tile_radius, paint_kit.lifted(base, palette.on_surface, lit));
    const ink = if (on) palette.on_primary else if (usable) palette.on_surface else palette.on_surface_variant;
    const icon_x = spot.x + tile_padding;
    const icon_width = try paint_kit.Kit.drawIcon(canvas, kit.icons, icon_x, spot.y, tile_height, iconOf(toggle, on), ink);
    const text_x = if (icon_width == 0) icon_x else icon_x + @as(i32, @intCast(icon_width + paint_kit.icon_gap));
    try kit.drawText(canvas, text_x, spot.y, tile_height, labelOf(toggle), ink);
}

const testing = std.testing;

test "idle inhibit is left out when the compositor cannot do it" {
    const configured = schema.ToggleList.of(&.{ .wifi, .idle_inhibit });
    try testing.expectEqual(@as(usize, 1), shown(&configured, &Data{}).len);
    try testing.expectEqual(@as(usize, 2), shown(&configured, &Data{ .idle_inhibit_available = true }).len);
}

test "the height follows the rows of tiles and no tiles take no room" {
    var configured = schema.ToggleList.of(&.{.dnd});
    const data = Data{};
    try testing.expectEqual(@as(u32, section_title.height + tile_height), height(&configured, &data));
    configured = schema.ToggleList.of(&.{ .wifi, .bluetooth, .dnd });
    try testing.expectEqual(@as(u32, section_title.height + 2 * tile_height + tile_gap), height(&configured, &data));
    try testing.expectEqual(@as(u32, 0), height(&schema.ToggleList{}, &data));
}

test "a tile turns its toggle the other way, and a dim one does nothing" {
    const configured = schema.ToggleList.of(&.{ .wifi, .dnd });
    var data = Data{};
    data.wifi = .{ .available = true, .enabled = true };
    try testing.expectEqual(pointed.Activation{ .action = .{ .set_wifi = false } }, activate(&configured, &data, 0));
    try testing.expectEqual(pointed.Activation.none, activate(&configured, &data, 1));
    data.notifications.enabled = true;
    try testing.expectEqual(pointed.Activation{ .action = .{ .set_dnd = true } }, activate(&configured, &data, 1));
    try testing.expectEqual(pointed.Activation.none, activate(&configured, &data, 5));
}

test "the pointer finds the tile under it" {
    const configured = schema.ToggleList.of(&.{ .wifi, .bluetooth, .dnd });
    const area = Rect{ .x = 16, .y = 16, .width = 348, .height = 200 };
    const second = tileArea(area, 1);
    const found = controlAt(area, &configured, &Data{}, @floatFromInt(second.x + 3), @floatFromInt(second.y + 3));
    try testing.expectEqual(@as(?pointed.Pointed, .{ .index = 1 }), found);
    try testing.expect(controlAt(area, &configured, &Data{}, 1, 1) == null);
}
