// SPDX-License-Identifier: GPL-3.0-or-later
//! The notification history section: the newest few entries as compact rows
//! (app and summary, with the time at the right) under a "Clear all" button.
//! A click on a row uses its default action when the sender still offers
//! one, else drops the entry from the history.

const std = @import("std");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const local_time = @import("../../clock/local_time.zig");
const paint_kit = @import("../../popout/widgets/paint_kit.zig");
const list_row = @import("../../popout/widgets/list_row.zig");
const panel_data = @import("../panel_data.zig");
const section_title = @import("section_title.zig");
const focus_ring = @import("focus_ring.zig");
const pointed = @import("pointed.zig");

const Rect = shapes.Rect;
const Notifications = panel_data.Notifications;

/// Space between two rows.
const row_gap = 4;
const row_radius = 8;
const row_icon = "notifications";
/// The button's size; its text is centred in it.
const button_height = 24;
const button_width = 88;
const button_text = "Clear all";
const off_text = "Notifications are off";
const empty_text = "No notifications";
/// Room for "app: summary".
const text_capacity = panel_data.row_summary_capacity + 64 + 2;

/// Where the history rows start, below the title.
fn listTop(area: Rect) i32 {
    return area.y + section_title.height;
}

fn rowTop(area: Rect, index: usize) i32 {
    return listTop(area) + @as(i32, @intCast(index * (list_row.height + row_gap)));
}

fn hasRows(notifications: *const Notifications) bool {
    return notifications.enabled and notifications.count > 0;
}

/// Height of the section.
pub fn height(notifications: *const Notifications) u32 {
    if (!hasRows(notifications)) return section_title.height + list_row.height;
    const rows: u32 = notifications.count;
    return section_title.height + rows * list_row.height + (rows - 1) * row_gap;
}

/// How many controls take the keyboard focus: the button, then the rows.
pub fn focusCount(notifications: *const Notifications) u8 {
    if (!hasRows(notifications)) return 0;
    return notifications.count + 1;
}

fn buttonArea(area: Rect) Rect {
    return .{
        .x = area.x + @as(i32, @intCast(area.width)) - button_width,
        .y = area.y + @divTrunc(@as(i32, section_title.height) - button_height, 2),
        .width = button_width,
        .height = button_height,
    };
}

/// The control under `x`, `y`, or null.
pub fn controlAt(area: Rect, notifications: *const Notifications, x: f64, y: f64) ?pointed.Pointed {
    if (!hasRows(notifications)) return null;
    if (paint_kit.rectContains(buttonArea(area), x, y)) return .{ .index = 0 };
    for (0..notifications.count) |index| {
        if (paint_kit.rectContains(list_row.area(area.x, rowTop(area, index), area.width), x, y)) {
            return .{ .index = @intCast(index + 1) };
        }
    }
    return null;
}

/// What using control `index` asks for.
pub fn activate(notifications: *const Notifications, index: u8) pointed.Activation {
    if (!hasRows(notifications) or index > notifications.count) return .none;
    if (index == 0) return .{ .action = .clear_notifications };
    return .{ .action = .{ .pick_notification = notifications.rows[index - 1].id } };
}

/// Draws the section in `area`.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, area: Rect, notifications: *const Notifications, focused: ?u8, hovered: ?u8) !void {
    try section_title.draw(kit, canvas, area, .notifications);
    if (!hasRows(notifications)) {
        const note = if (notifications.enabled) empty_text else off_text;
        return kit.drawText(canvas, area.x, listTop(area), list_row.height, note, kit.palette.on_surface_variant);
    }
    try drawButton(kit, canvas, area, focused == 0, hovered == 0);
    for (notifications.list(), 0..) |*entry, index| {
        const number: u8 = @intCast(index + 1);
        try drawRow(kit, canvas, area, index, entry, focused == number, hovered == number);
    }
}

fn drawButton(kit: paint_kit.Kit, canvas: Canvas, area: Rect, focused: bool, lit: bool) !void {
    const spot = buttonArea(area);
    if (focused) focus_ring.drawAroundRect(canvas, spot, button_height / 2, kit.palette.primary);
    const base = kit.palette.surface_container_high;
    shapes.fillRoundedRect(canvas, spot, button_height / 2, paint_kit.lifted(base, kit.palette.on_surface, if (lit) 1 else 0));
    const text_width: i32 = @intCast(try kit.font.measure(button_text));
    const text_x = spot.x + @divTrunc(@as(i32, button_width) - text_width, 2);
    try kit.drawText(canvas, text_x, spot.y, button_height, button_text, kit.palette.on_surface);
}

fn drawRow(kit: paint_kit.Kit, canvas: Canvas, area: Rect, index: usize, entry: *const panel_data.HistoryRow, focused: bool, lit: bool) !void {
    const top = rowTop(area, index);
    if (focused) focus_ring.drawAroundRect(canvas, list_row.area(area.x, top, area.width), row_radius, kit.palette.primary);
    var text_buffer: [text_capacity]u8 = undefined;
    var time_buffer: [local_time.buffer_capacity]u8 = undefined;
    try list_row.draw(kit, canvas, area.x, top, area.width, .{
        .icon = row_icon,
        .text = rowText(entry, &text_buffer),
        // A time that cannot be read is left off the row.
        .trailing = local_time.format(entry.received_unix_s, &time_buffer, false) catch "",
        .hover = if (lit) 1 else 0,
    });
}

// "app: summary", or the summary alone when the app is unnamed.
fn rowText(entry: *const panel_data.HistoryRow, buffer: *[text_capacity]u8) []const u8 {
    const app = entry.app.slice();
    if (app.len == 0) return entry.summary.slice();
    // The buffer holds an app, a summary and the separator at their caps.
    return std.fmt.bufPrint(buffer, "{s}: {s}", .{ app, entry.summary.slice() }) catch unreachable;
}

const testing = std.testing;

fn historyOf(count: u8) Notifications {
    var notifications = Notifications{ .enabled = true, .count = count, .total = count };
    for (0..count) |index| notifications.rows[index].id = @intCast(index + 10);
    return notifications;
}

test "an empty or switched off history keeps one row for its note" {
    try testing.expectEqual(@as(u32, section_title.height + list_row.height), height(&Notifications{}));
    try testing.expectEqual(@as(u32, section_title.height + list_row.height), height(&historyOf(0)));
    try testing.expectEqual(@as(u8, 0), focusCount(&historyOf(0)));
}

test "the rows add to the height and the button comes first in focus" {
    const history = historyOf(3);
    try testing.expectEqual(@as(u32, section_title.height + 3 * list_row.height + 2 * row_gap), height(&history));
    try testing.expectEqual(@as(u8, 4), focusCount(&history));
}

test "the button clears and a row picks its entry" {
    const history = historyOf(2);
    try testing.expectEqual(pointed.Activation{ .action = .clear_notifications }, activate(&history, 0));
    try testing.expectEqual(pointed.Activation{ .action = .{ .pick_notification = 11 } }, activate(&history, 2));
    try testing.expectEqual(pointed.Activation.none, activate(&history, 3));
    try testing.expectEqual(pointed.Activation.none, activate(&Notifications{}, 0));
}

test "the row text names the app when there is one" {
    var entry = panel_data.HistoryRow{};
    entry.summary = .of("Hello");
    var buffer: [text_capacity]u8 = undefined;
    try testing.expectEqualStrings("Hello", rowText(&entry, &buffer));
    entry.app = .of("mail");
    try testing.expectEqualStrings("mail: Hello", rowText(&entry, &buffer));
}
