// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the bar's three areas (left, center, right) go. Each area that shows
//! something is one rounded pill; this file only does the arithmetic, so it
//! can be tested without a compositor.

const std = @import("std");
const schema = @import("../config/schema.zig");
const shapes = @import("../draw/shapes.zig");

/// Height of an area pill; a lower bar shrinks it to fit.
pub const pill_height = 26;
/// Space between the bar's ends and the pills, and between two pills.
pub const area_margin = 6;
/// Space inside a pill on either side of its content.
pub const pill_padding = 8;
/// Space between two items in the same pill.
pub const module_gap = 12;
/// Most items one area holds: its modules plus the label icon on the left.
pub const max_items = schema.max_bar_modules + 1;

/// The three areas, in the order `place` takes them.
pub const Area = enum { left, center, right };
pub const area_count = 3;

/// Where one area and its items go. An item of width 0 is hidden; its
/// position is meaningless.
pub const AreaPlacement = struct {
    /// Null when the area shows nothing.
    pill: ?shapes.Rect = null,
    item_x: [max_items]i32 = @splat(0),
};

/// Returns the width of the items `widths` side by side, with a gap between
/// each two that are shown. Hidden items (width 0) take no space.
pub fn contentWidth(widths: []const u32) u32 {
    var total: u32 = 0;
    var shown: u32 = 0;
    for (widths) |width| {
        if (width == 0) continue;
        total += width;
        shown += 1;
    }
    if (shown == 0) return 0;
    return total + (shown - 1) * module_gap;
}

/// Returns the width of the pill around `widths`, or 0 when nothing shows.
pub fn pillWidth(widths: []const u32) u32 {
    const content = contentWidth(widths);
    if (content == 0) return 0;
    return content + 2 * pill_padding;
}

/// Returns how wide the center pill's content may be without touching the
/// left and right pills, on a bar `bar_width` pixels wide.
pub fn centerRoom(bar_width: u32, left_widths: []const u32, right_widths: []const u32) u32 {
    const span = centerSpan(bar_width, pillWidth(left_widths), pillWidth(right_widths));
    const width = span.end - span.start;
    if (width <= 2 * pill_padding) return 0;
    return @intCast(width - 2 * pill_padding);
}

/// Places the pills and items of all three areas on a bar of the given size.
/// `areas` holds the item widths of each area, in `Area` order.
pub fn place(bar_width: u32, bar_height: u32, areas: [area_count][]const u32) [area_count]AreaPlacement {
    const left_width = pillWidth(areas[@backingInt(Area.left)]);
    const right_width = pillWidth(areas[@backingInt(Area.right)]);
    const center_width = pillWidth(areas[@backingInt(Area.center)]);

    const right_x = @as(i64, bar_width) - area_margin - right_width;
    const span = centerSpan(bar_width, left_width, right_width);
    var result: [area_count]AreaPlacement = @splat(.{});
    result[@backingInt(Area.left)] = placeArea(area_margin, left_width, bar_height, areas[@backingInt(Area.left)]);
    result[@backingInt(Area.right)] = placeArea(right_x, right_width, bar_height, areas[@backingInt(Area.right)]);
    result[@backingInt(Area.center)] = placeCenter(span, bar_width, center_width, bar_height, areas[@backingInt(Area.center)]);
    return result;
}

/// Returns the baseline that centres a text box (ascent above, descent below)
/// in a bar `height` pixels high.
pub fn centredBaseline(height: u32, ascent: i32, descent: i32) i32 {
    return @divTrunc(@as(i32, @intCast(height)) + ascent - descent, 2);
}

// The stretch of bar the center pill may use, as start and end columns.
const Span = struct { start: i64, end: i64 };

fn centerSpan(bar_width: u32, left_width: u32, right_width: u32) Span {
    const start: i64 = if (left_width == 0) area_margin else 2 * area_margin + @as(i64, left_width);
    const right_edge: i64 = if (right_width == 0) bar_width else @as(i64, bar_width) - area_margin - right_width;
    const end = right_edge - area_margin;
    return .{ .start = start, .end = @max(start, end) };
}

// Centred on the bar, pushed off the side pills, and clipped to the span if
// it is still too wide.
fn placeCenter(span: Span, bar_width: u32, width: u32, bar_height: u32, widths: []const u32) AreaPlacement {
    var x = @divTrunc(@as(i64, bar_width) - width, 2);
    if (x + width > span.end) x = span.end - width;
    if (x < span.start) x = span.start;
    var placement = placeArea(x, width, bar_height, widths);
    if (placement.pill == null) return placement;
    const visible = span.end - x;
    if (visible <= 0) {
        placement.pill = null;
    } else if (visible < width) {
        placement.pill.?.width = @intCast(visible);
    }
    return placement;
}

fn placeArea(x: i64, width: u32, bar_height: u32, widths: []const u32) AreaPlacement {
    var placement = AreaPlacement{};
    if (width == 0) return placement;
    const height = @min(pill_height, bar_height);
    placement.pill = .{
        .x = @intCast(x),
        .y = @intCast((bar_height - height) / 2),
        .width = width,
        .height = height,
    };
    var item_x = x + pill_padding;
    for (widths, 0..) |item_width, index| {
        placement.item_x[index] = @intCast(item_x);
        if (item_width != 0) item_x += item_width + module_gap;
    }
    return placement;
}

const testing = std.testing;
const bar_width_for_tests = 1280;
const bar_height_for_tests = 36;

test "content width adds gaps only between shown items" {
    try testing.expectEqual(@as(u32, 0), contentWidth(&.{ 0, 0 }));
    try testing.expectEqual(@as(u32, 50), contentWidth(&.{ 0, 50, 0 }));
    try testing.expectEqual(@as(u32, 50 + module_gap + 20), contentWidth(&.{ 50, 0, 20 }));
    try testing.expectEqual(@as(u32, 50 + 2 * pill_padding), pillWidth(&.{50}));
}

test "left and right pills hug the bar ends" {
    const areas = place(bar_width_for_tests, bar_height_for_tests, .{ &.{234}, &.{}, &.{40} });
    const left = areas[0].pill.?;
    try testing.expectEqual(@as(i32, area_margin), left.x);
    try testing.expectEqual(@as(u32, 234 + 2 * pill_padding), left.width);
    try testing.expectEqual(@as(i32, (bar_height_for_tests - pill_height) / 2), left.y);
    try testing.expectEqual(@as(i32, area_margin + pill_padding), areas[0].item_x[0]);
    const right = areas[2].pill.?;
    try testing.expectEqual(@as(i64, bar_width_for_tests - area_margin), @as(i64, right.x) + right.width);
    try testing.expect(areas[1].pill == null);
}

test "the center pill is centred when there is room" {
    const areas = place(bar_width_for_tests, bar_height_for_tests, .{ &.{100}, &.{200}, &.{100} });
    const center = areas[1].pill.?;
    try testing.expectEqual(@as(i32, (bar_width_for_tests - 216) / 2), center.x);
}

test "the center pill is pushed off a wide left pill" {
    const areas = place(bar_width_for_tests, bar_height_for_tests, .{ &.{700}, &.{200}, &.{} });
    const left = areas[0].pill.?;
    const center = areas[1].pill.?;
    try testing.expectEqual(left.x + @as(i32, @intCast(left.width)) + area_margin, center.x);
}

test "a center pill without room is clipped" {
    const areas = place(400, bar_height_for_tests, .{ &.{150}, &.{300}, &.{100} });
    const center = areas[1].pill.?;
    const right = areas[2].pill.?;
    try testing.expect(center.x + @as(i32, @intCast(center.width)) + area_margin <= right.x);
}

test "center room is what lies between the side pills" {
    const room = centerRoom(bar_width_for_tests, &.{100}, &.{100});
    const sides = 2 * (area_margin + 100 + 2 * pill_padding + area_margin);
    try testing.expectEqual(@as(u32, bar_width_for_tests - sides - 2 * pill_padding), room);
    try testing.expectEqual(@as(u32, 0), centerRoom(100, &.{200}, &.{200}));
}

test "a low bar shrinks the pill" {
    const low_bar = 20;
    const areas = place(bar_width_for_tests, low_bar, .{ &.{10}, &.{}, &.{} });
    try testing.expectEqual(@as(u32, low_bar), areas[0].pill.?.height);
}

test "the baseline centres the text box" {
    // A box 10 up and 4 down in a 36 px bar spans rows 11 to 25.
    try testing.expectEqual(@as(i32, 21), centredBaseline(36, 10, 4));
}
