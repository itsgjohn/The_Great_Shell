// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the settings window's parts sit on its surface: the window centred
//! (its named size, clamped to the surface), the section list on the left,
//! the page title, the scrolled rows of the page on the right and a status
//! line at the bottom. Also the parts inside one row and what a pointer
//! position is over. Pure geometry; the painter and the hit test share it.

const std = @import("std");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const settings_stops = @import("settings_stops.zig");

const Rect = shapes.Rect;
const Part = settings_stops.Part;

/// The window's size when the surface has room for it.
pub const window_width = 880;
pub const window_height = 600;
/// Space kept between the window and the surface's edge.
pub const window_margin = 16;
/// Space between the window's edge and its content.
pub const padding = 16;
/// Width of the section list.
pub const sidebar_width = 200;
/// Height of one section in the list.
pub const section_row_height = 30;
/// Height of the page title and of the status line.
pub const title_height = 36;
pub const status_height = 28;
/// A setting's row (label line and help line) and a list item's row.
pub const value_row_height = 56;
pub const item_row_height = 32;
/// The value control on the right of a row and the button beside it.
pub const value_width = 240;
pub const side_button_width = 72;
pub const control_height = 28;
pub const control_gap = 8;
/// The `-` / `+` (or `<` / `>`) buttons at the ends of a value control.
pub const step_button_width = 28;
/// How far list items are indented under their setting.
pub const item_indent = 24;
/// The quick switch on a section that has an `enabled` key.
pub const switch_width = 40;
pub const switch_height = 22;

/// What a part of a row does when clicked.
pub const RowPart = enum { body, decrease, increase, field, reset, move_up, move_down, remove, add_item };

/// What a pointer position is over.
pub const Hit = union(enum) {
    /// Around the window: a click closes it.
    outside,
    /// The window but nothing that reacts.
    window,
    /// A section in the list, by index.
    section: usize,
    /// A section's quick switch.
    section_switch: usize,
    /// A row of the page, by stop index.
    row: struct { stop: usize, part: RowPart },
};

/// How far each scrolled area is scrolled, in pixels.
pub const Scroll = struct {
    sections: u32 = 0,
    rows: u32 = 0,
};

/// The height of the row for `part`.
pub fn rowHeight(part: Part) u32 {
    return switch (part) {
        .value => value_row_height,
        .item, .add => item_row_height,
    };
}

/// The top of row `index`, counted from the top of the page's content.
pub fn rowTop(stops: []const settings_stops.Stop, index: usize) u32 {
    var top: u32 = 0;
    for (stops[0..index]) |stop| top += rowHeight(stop.part);
    return top;
}

/// The height of all the rows together.
pub fn contentHeight(stops: []const settings_stops.Stop) u32 {
    return rowTop(stops, stops.len);
}

/// The scroll offset that keeps `top`..`top + height` inside a view of
/// `view_height` pixels, moving `scroll` as little as possible.
pub fn keepVisible(scroll: u32, top: u32, height: u32, view_height: u32) u32 {
    if (top < scroll) return top;
    if (top + height > scroll + view_height) return (top + height) -| view_height;
    return scroll;
}

/// `scroll` limited so the content's end does not rise above the view's.
pub fn clampScroll(scroll: u32, content_height: u32, view_height: u32) u32 {
    return @min(scroll, content_height -| view_height);
}

/// How tall the two scrolled areas are on screen, for keeping the focus in
/// view and limiting the scroll.
pub const Heights = struct { sections: u32, rows: u32 };

/// Pixels an area scrolls per unit of wheel movement.
const scroll_pixels_per_unit = 2;

/// `scroll` after a wheel turn of `amount` over the section list (when
/// `on_sections`) or the page, kept within the content.
pub fn wheelScroll(scroll: Scroll, on_sections: bool, amount: f64, stops: []const settings_stops.Stop, section_count: usize, heights: Heights) Scroll {
    var next = scroll;
    const target = if (on_sections) &next.sections else &next.rows;
    const content: u32 = if (on_sections) @intCast(section_count * section_row_height) else contentHeight(stops);
    const view_height = if (on_sections) heights.sections else heights.rows;
    const pixels: i64 = @intFromFloat(amount * scroll_pixels_per_unit);
    const moved: u32 = @intCast(std.math.clamp(@as(i64, target.*) + pixels, 0, std.math.maxInt(u32)));
    target.* = clampScroll(moved, content, view_height);
    return next;
}

/// `scroll` moved just enough to show section `section` and row `focus`.
pub fn focusScroll(scroll: Scroll, section: usize, stops: []const settings_stops.Stop, focus: usize, heights: Heights) Scroll {
    var next = scroll;
    const section_top: u32 = @intCast(section * section_row_height);
    next.sections = keepVisible(scroll.sections, section_top, section_row_height, heights.sections);
    if (stops.len == 0) return next;
    const shown = keepVisible(scroll.rows, rowTop(stops, focus), rowHeight(stops[focus].part), heights.rows);
    next.rows = clampScroll(shown, contentHeight(stops), heights.rows);
    return next;
}

/// The placed parts for one surface size.
pub const Layout = struct {
    window: Rect,
    sidebar: Rect,
    title: Rect,
    /// The visible part of the page's rows.
    pane: Rect,
    status: Rect,
    scroll: Scroll,

    /// Places the window centred on a `surface_width` x `surface_height`
    /// surface.
    pub fn compute(surface_width: u32, surface_height: u32, scroll: Scroll) Layout {
        const width = @min(window_width, surface_width -| 2 * window_margin);
        const height = @min(window_height, surface_height -| 2 * window_margin);
        const left: i32 = @intCast((surface_width -| width) / 2);
        const top: i32 = @intCast((surface_height -| height) / 2);
        const inner_height = height -| 2 * padding;
        const pane_left = left + padding + sidebar_width + padding;
        const pane_width = width -| (3 * padding + sidebar_width);
        const pane_top = top + padding + title_height;
        return .{
            .window = .{ .x = left, .y = top, .width = width, .height = height },
            .sidebar = .{ .x = left + padding, .y = top + padding, .width = sidebar_width, .height = inner_height },
            .title = .{ .x = pane_left, .y = top + padding, .width = pane_width, .height = title_height },
            .pane = .{ .x = pane_left, .y = pane_top, .width = pane_width, .height = inner_height -| (title_height + status_height) },
            .status = .{ .x = pane_left, .y = top + @as(i32, @intCast(height)) - padding - status_height, .width = pane_width, .height = status_height },
            .scroll = scroll,
        };
    }

    /// The row of section `index` in the list, scrolled.
    pub fn sectionRow(self: Layout, index: usize) Rect {
        const top: i32 = @intCast(index * section_row_height);
        return .{
            .x = self.sidebar.x,
            .y = self.sidebar.y + top - @as(i32, @intCast(self.scroll.sections)),
            .width = self.sidebar.width,
            .height = section_row_height,
        };
    }

    /// The quick switch of the section drawn in `row`.
    pub fn sectionSwitch(section_row: Rect) Rect {
        const x = section_row.x + @as(i32, @intCast(section_row.width)) - control_gap - switch_width;
        return .{ .x = x, .y = centredTop(section_row, switch_height), .width = switch_width, .height = switch_height };
    }

    /// The rectangle of row `index` of `stops`, scrolled.
    pub fn row(self: Layout, stops: []const settings_stops.Stop, index: usize) Rect {
        const top: i32 = @intCast(rowTop(stops, index));
        const indent: u32 = if (stops[index].part == .value) 0 else item_indent;
        return .{
            .x = self.pane.x + @as(i32, @intCast(indent)),
            .y = self.pane.y + top - @as(i32, @intCast(self.scroll.rows)),
            .width = self.pane.width -| indent,
            .height = rowHeight(stops[index].part),
        };
    }

    /// True when `rect` lies wholly inside `area`, so it is drawn.
    pub fn shows(area: Rect, rect: Rect) bool {
        return rect.y >= area.y and rect.y + @as(i32, @intCast(rect.height)) <= area.y + @as(i32, @intCast(area.height));
    }

    /// What the point `x`, `y` is over. `stops` are the page's rows and
    /// `section_count` the length of the section list.
    pub fn hitAt(self: Layout, x: f64, y: f64, stops: []const settings_stops.Stop, section_count: usize) Hit {
        if (!paint_kit.rectContains(self.window, x, y)) return .outside;
        if (paint_kit.rectContains(self.sidebar, x, y)) return self.sectionHit(x, y, section_count);
        if (!paint_kit.rectContains(self.pane, x, y)) return .window;
        for (0..stops.len) |index| {
            const rect = self.row(stops, index);
            if (!paint_kit.rectContains(rect, x, y)) continue;
            return .{ .row = .{ .stop = index, .part = rowPartAt(rect, stops[index].part, x, y) } };
        }
        return .window;
    }

    fn sectionHit(self: Layout, x: f64, y: f64, section_count: usize) Hit {
        for (0..section_count) |index| {
            const rect = self.sectionRow(index);
            if (!paint_kit.rectContains(rect, x, y)) continue;
            if (paint_kit.rectContains(sectionSwitch(rect), x, y)) return .{ .section_switch = index };
            return .{ .section = index };
        }
        return .window;
    }
};

/// The value control of a row: right of the label, left of the side button.
pub fn valueArea(row_rect: Rect) Rect {
    const right = row_rect.x + @as(i32, @intCast(row_rect.width)) - side_button_width - control_gap;
    return .{ .x = right - value_width, .y = centredTop(row_rect, control_height), .width = value_width, .height = control_height };
}

/// The button right of the value control: Reset, Remove or Add.
pub fn sideButton(row_rect: Rect) Rect {
    const x = row_rect.x + @as(i32, @intCast(row_rect.width)) - side_button_width;
    return .{ .x = x, .y = centredTop(row_rect, control_height), .width = side_button_width, .height = control_height };
}

/// The step-down button at the left end of a value control.
pub fn decreaseArea(row_rect: Rect) Rect {
    const area = valueArea(row_rect);
    return .{ .x = area.x, .y = area.y, .width = step_button_width, .height = area.height };
}

/// The step-up button at the right end of a value control.
pub fn increaseArea(row_rect: Rect) Rect {
    const area = valueArea(row_rect);
    const x = area.x + @as(i32, @intCast(area.width - step_button_width));
    return .{ .x = x, .y = area.y, .width = step_button_width, .height = area.height };
}

/// The left and right halves of a list item's value area: Up and Down.
pub fn moveUpArea(row_rect: Rect) Rect {
    const area = valueArea(row_rect);
    return .{ .x = area.x, .y = area.y, .width = area.width / 2 - control_gap / 2, .height = area.height };
}

/// See `moveUpArea`.
pub fn moveDownArea(row_rect: Rect) Rect {
    const area = valueArea(row_rect);
    const half = area.width / 2;
    return .{ .x = area.x + @as(i32, @intCast(half + control_gap / 2)), .y = area.y, .width = half - control_gap / 2, .height = area.height };
}

// Which part of a row of kind `part` the point is on. The value row's
// stepper ends are told apart from its field by the caller, which knows
// the setting's kind.
fn rowPartAt(row_rect: Rect, part: Part, x: f64, y: f64) RowPart {
    const side = paint_kit.rectContains(sideButton(row_rect), x, y);
    switch (part) {
        .value => {
            if (side) return .reset;
            if (paint_kit.rectContains(decreaseArea(row_rect), x, y)) return .decrease;
            if (paint_kit.rectContains(increaseArea(row_rect), x, y)) return .increase;
            if (paint_kit.rectContains(valueArea(row_rect), x, y)) return .field;
        },
        .item => {
            if (side) return .remove;
            if (paint_kit.rectContains(moveUpArea(row_rect), x, y)) return .move_up;
            if (paint_kit.rectContains(moveDownArea(row_rect), x, y)) return .move_down;
        },
        .add => {
            if (side) return .add_item;
            if (paint_kit.rectContains(decreaseArea(row_rect), x, y)) return .decrease;
            if (paint_kit.rectContains(increaseArea(row_rect), x, y)) return .increase;
            if (paint_kit.rectContains(valueArea(row_rect), x, y)) return .field;
        },
    }
    return .body;
}

fn centredTop(area: Rect, height: u32) i32 {
    return area.y + @divTrunc(@as(i32, @intCast(area.height)) - @as(i32, @intCast(height)), 2);
}

const testing = std.testing;

const sample_stops = [_]settings_stops.Stop{
    .{ .setting = 0, .part = .value },
    .{ .setting = 1, .part = .value },
    .{ .setting = 1, .part = .{ .item = 0 } },
    .{ .setting = 1, .part = .add },
};

test "the window is centred and clamped to a small surface" {
    const big = Layout.compute(1280, 720, .{});
    try testing.expectEqual(@as(i32, 200), big.window.x);
    try testing.expectEqual(@as(u32, window_width), big.window.width);
    const small = Layout.compute(600, 400, .{});
    try testing.expectEqual(@as(u32, 600 - 2 * window_margin), small.window.width);
    try testing.expectEqual(@as(i32, window_margin), small.window.y);
}

test "rows stack by their kind and scroll together" {
    try testing.expectEqual(@as(u32, 2 * value_row_height), rowTop(&sample_stops, 2));
    try testing.expectEqual(@as(u32, 2 * value_row_height + 2 * item_row_height), contentHeight(&sample_stops));
    const layout = Layout.compute(1280, 720, .{ .rows = 10 });
    const second = layout.row(&sample_stops, 1);
    try testing.expectEqual(layout.pane.y + value_row_height - 10, second.y);
    try testing.expectEqual(layout.pane.x + item_indent, layout.row(&sample_stops, 2).x);
}

test "keeping a row visible scrolls as little as possible" {
    try testing.expectEqual(@as(u32, 0), keepVisible(0, 40, 20, 100));
    try testing.expectEqual(@as(u32, 30), keepVisible(50, 30, 20, 100));
    try testing.expectEqual(@as(u32, 60), keepVisible(0, 140, 20, 100));
    try testing.expectEqual(@as(u32, 50), clampScroll(80, 150, 100));
    try testing.expectEqual(@as(u32, 0), clampScroll(80, 50, 100));
}

test "the wheel scrolls within the content and the focus pulls the view" {
    const heights = Heights{ .sections = 60, .rows = 100 };
    const down = wheelScroll(.{}, false, 1000, &sample_stops, 3, heights);
    try testing.expectEqual(contentHeight(&sample_stops) - heights.rows, down.rows);
    try testing.expectEqual(@as(u32, 30), wheelScroll(.{}, true, 1000, &sample_stops, 3, heights).sections);
    const focused = focusScroll(.{}, 2, &sample_stops, 3, heights);
    try testing.expectEqual(@as(u32, 30), focused.sections);
    try testing.expectEqual(contentHeight(&sample_stops) - heights.rows, focused.rows);
}

test "the pointer finds sections, switches, rows and their parts" {
    const layout = Layout.compute(1280, 720, .{});
    try testing.expect(layout.hitAt(5, 5, &sample_stops, 3) == .outside);
    const section = layout.sectionRow(1);
    try testing.expectEqual(Hit{ .section = 1 }, layout.hitAt(@floatFromInt(section.x + 4), @floatFromInt(section.y + 4), &sample_stops, 3));
    const knob = Layout.sectionSwitch(section);
    try testing.expectEqual(Hit{ .section_switch = 1 }, layout.hitAt(@floatFromInt(knob.x + 2), @floatFromInt(knob.y + 2), &sample_stops, 3));
    const first = layout.row(&sample_stops, 0);
    const reset = sideButton(first);
    const reset_hit = layout.hitAt(@floatFromInt(reset.x + 2), @floatFromInt(reset.y + 2), &sample_stops, 3);
    try testing.expectEqual(RowPart.reset, reset_hit.row.part);
    const item = layout.row(&sample_stops, 2);
    const down = moveDownArea(item);
    const down_hit = layout.hitAt(@floatFromInt(down.x + 2), @floatFromInt(down.y + 2), &sample_stops, 3);
    try testing.expectEqual(@as(usize, 2), down_hit.row.stop);
    try testing.expectEqual(RowPart.move_down, down_hit.row.part);
    const label_hit = layout.hitAt(@floatFromInt(first.x + 2), @floatFromInt(first.y + 2), &sample_stops, 3);
    try testing.expectEqual(RowPart.body, label_hit.row.part);
}
