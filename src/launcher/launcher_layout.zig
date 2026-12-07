// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the launcher's parts sit on its full-screen surface: the panel
//! centred across, a quarter down; the search field at its top; the result
//! rows below. Also says what a pointer position is over. Pure geometry.

const std = @import("std");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");

const Rect = shapes.Rect;

/// Space between the panel's edge and its content.
pub const panel_padding = 16;
/// Height of the search field.
pub const field_height = 44;
/// Space between the search field and the first row.
pub const field_gap = 8;
/// Height of one result row and the space between two rows.
pub const row_height = 44;
pub const row_gap = 4;
/// The panel's top edge sits this fraction (1/n) down the output, so it
/// does not jump when the number of rows changes.
const top_divisor = 4;
/// Least space kept between the panel and the output's edges.
const edge_margin = 16;

/// What a pointer position is over.
pub const Hit = union(enum) {
    /// The dimmed backdrop around the panel: a click closes the launcher.
    outside,
    /// The panel but no row.
    panel,
    /// The result row with this index (counting every row, not only the
    /// visible ones).
    row: usize,
};

/// The placed parts for one surface size and one set of rows.
pub const Layout = struct {
    panel: Rect,
    field: Rect,
    /// Top of the first visible row.
    rows_top: i32,
    /// Index of the first visible row: rows scroll when the selection goes
    /// past the bottom of the space.
    first_row: usize,
    /// How many rows are drawn.
    visible_rows: usize,

    /// Places the panel (`panel_width` wide, fewer when the output is
    /// narrower) on a `surface_width` x `surface_height` surface for
    /// `row_count` rows with row `selected` kept in view.
    pub fn compute(surface_width: u32, surface_height: u32, panel_width: u32, row_count: usize, selected: usize) Layout {
        const width = @min(panel_width, surface_width -| 2 * edge_margin);
        const top: i32 = @intCast(surface_height / top_divisor);
        const fit = rowsThatFit(surface_height, top);
        const visible = @min(row_count, fit);
        const first = if (selected >= fit) selected - fit + 1 else 0;
        // An empty list still keeps one row of room for the "no results" line.
        const slots = @max(visible, 1);
        const rows_height = slots * row_height + (slots - 1) * row_gap;
        const height = 2 * panel_padding + field_height + field_gap + rows_height;
        const left: i32 = @intCast((surface_width - width) / 2);
        const inner_width = width -| 2 * panel_padding;
        return .{
            .panel = .{ .x = left, .y = top, .width = width, .height = @intCast(height) },
            .field = .{ .x = left + panel_padding, .y = top + panel_padding, .width = inner_width, .height = field_height },
            .rows_top = top + panel_padding + field_height + field_gap,
            .first_row = first,
            .visible_rows = visible,
        };
    }

    /// The rectangle of the `slot`-th visible row (0 is the top one).
    pub fn rowRect(self: Layout, slot: usize) Rect {
        const pitch = row_height + row_gap;
        return .{
            .x = self.field.x,
            .y = self.rows_top + @as(i32, @intCast(slot * pitch)),
            .width = self.field.width,
            .height = row_height,
        };
    }

    /// What the point `x`, `y` is over.
    pub fn hitAt(self: Layout, x: f64, y: f64) Hit {
        if (!paint_kit.rectContains(self.panel, x, y)) return .outside;
        for (0..self.visible_rows) |slot| {
            if (paint_kit.rectContains(self.rowRect(slot), x, y)) return .{ .row = self.first_row + slot };
        }
        return .panel;
    }
};

// How many rows fit below `top` before the bottom margin; at least one.
fn rowsThatFit(surface_height: u32, top: i32) usize {
    const fixed = @as(u32, @intCast(top)) + 2 * panel_padding + field_height + field_gap + edge_margin;
    const room = surface_height -| fixed;
    return @max((room + row_gap) / (row_height + row_gap), 1);
}

const testing = std.testing;

test "the panel is centred across and a quarter down" {
    const layout = Layout.compute(1280, 720, 560, 3, 0);
    try testing.expectEqual(@as(i32, 360), layout.panel.x);
    try testing.expectEqual(@as(i32, 180), layout.panel.y);
    try testing.expectEqual(@as(i32, 248), layout.rows_top);
    // 16 + 44 + 8 + 3 rows of 44 with 2 gaps of 4 + 16.
    try testing.expectEqual(@as(u32, 224), layout.panel.height);
}

test "a point finds its row, the panel or the backdrop" {
    const layout = Layout.compute(1280, 720, 560, 3, 0);
    try testing.expectEqual(Hit{ .row = 1 }, layout.hitAt(640, 318));
    try testing.expectEqual(Hit.panel, layout.hitAt(640, 200));
    try testing.expectEqual(Hit.outside, layout.hitAt(100, 600));
}

test "an empty list keeps room for one line" {
    const layout = Layout.compute(1280, 720, 560, 0, 0);
    try testing.expectEqual(@as(usize, 0), layout.visible_rows);
    try testing.expectEqual(@as(u32, 128), layout.panel.height);
}

test "rows past the bottom scroll with the selection" {
    const layout = Layout.compute(1280, 400, 560, 20, 10);
    try testing.expect(layout.visible_rows < 20);
    try testing.expectEqual(@as(usize, 10), layout.first_row + layout.visible_rows - 1);
    const bottom = layout.panel.y + @as(i32, @intCast(layout.panel.height));
    try testing.expect(bottom <= 400);
}

test "a narrow output narrows the panel" {
    const layout = Layout.compute(300, 720, 560, 1, 0);
    try testing.expectEqual(@as(u32, 268), layout.panel.width);
}
