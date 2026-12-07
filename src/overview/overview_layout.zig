// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the overview's parts sit on its full-screen surface: a centred
//! panel holding a grid of nine tag cells (shaped like the monitor), each
//! with its tag number on top and its windows as boxes placed where they
//! sit on the monitor, scaled down. Also says what a pointer position is
//! over. Pure geometry.

const std = @import("std");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const overview_contents = @import("overview_contents.zig");

const Rect = shapes.Rect;
const Contents = overview_contents.Contents;
const Geometry = overview_contents.Geometry;
const tag_count = overview_contents.tag_count;

/// How much of the surface's width and height the panel may use, in percent.
const surface_share_percent = 90;
const percent = 100;
/// Space between the panel's edge and the grid.
pub const panel_padding = 24;
/// Space between two cells.
pub const cell_gap = 16;
/// The row at the top of a cell holding the tag number.
pub const header_height = 28;
/// Space around the window area inside a cell, below the header.
pub const cell_padding = 8;
/// Smallest side of a window box, so a tiny window can still be clicked.
pub const min_window_side = 12;

/// What a pointer position is over.
pub const Hit = union(enum) {
    /// The dimmed backdrop around the panel: a click closes the overview.
    outside,
    /// The panel between cells.
    panel,
    /// Cell `index` (tag `index + 1`) but none of its windows.
    cell: usize,
    /// A window: its cell and its position in the cell's list.
    window: WindowSpot,

    pub const WindowSpot = struct { cell: usize, position: usize };
};

/// The placed panel and cells for one surface size.
pub const Layout = struct {
    panel: Rect,
    cells: [tag_count]Rect,
    columns: usize,

    /// Places `columns` cells per row, centred on a `surface_width` x
    /// `surface_height` surface, each cell's window area shaped like `area`
    /// (the surface's shape when `area` is empty).
    pub fn compute(surface_width: u32, surface_height: u32, columns: u32, area: Geometry) Layout {
        const column_count: u32 = std.math.clamp(columns, 1, tag_count);
        const row_count: u32 = (tag_count + column_count - 1) / column_count;
        const shape = areaShape(area, surface_width, surface_height);
        const room_width = (surface_width * surface_share_percent / percent) -| (2 * panel_padding + (column_count - 1) * cell_gap);
        const room_height = (surface_height * surface_share_percent / percent) -| (2 * panel_padding + (row_count - 1) * cell_gap);

        // As wide as the room allows, unless the cells then grow too tall.
        var content_width = (room_width / column_count) -| (2 * cell_padding);
        var content_height = content_width * shape.height / shape.width;
        if ((header_height + content_height + cell_padding) * row_count > room_height) {
            content_height = (room_height / row_count) -| (header_height + cell_padding);
            content_width = content_height * shape.width / shape.height;
        }
        const cell_width = content_width + 2 * cell_padding;
        const cell_height = header_height + content_height + cell_padding;
        const panel_width = column_count * cell_width + (column_count - 1) * cell_gap + 2 * panel_padding;
        const panel_height = row_count * cell_height + (row_count - 1) * cell_gap + 2 * panel_padding;
        var layout = Layout{
            .panel = .{
                .x = @intCast((surface_width -| panel_width) / 2),
                .y = @intCast((surface_height -| panel_height) / 2),
                .width = panel_width,
                .height = panel_height,
            },
            .cells = undefined,
            .columns = column_count,
        };
        for (0..tag_count) |index| {
            const column: i32 = @intCast(index % column_count);
            const row: i32 = @intCast(index / column_count);
            layout.cells[index] = .{
                .x = layout.panel.x + panel_padding + column * @as(i32, @intCast(cell_width + cell_gap)),
                .y = layout.panel.y + panel_padding + row * @as(i32, @intCast(cell_height + cell_gap)),
                .width = cell_width,
                .height = cell_height,
            };
        }
        return layout;
    }

    /// The row with the tag number of cell `index`.
    pub fn headerOf(self: Layout, index: usize) Rect {
        const cell = self.cells[index];
        return .{ .x = cell.x + cell_padding, .y = cell.y, .width = cell.width -| 2 * cell_padding, .height = header_height };
    }

    /// The part of cell `index` that stands for the monitor.
    pub fn contentOf(self: Layout, index: usize) Rect {
        const cell = self.cells[index];
        return .{
            .x = cell.x + cell_padding,
            .y = cell.y + header_height,
            .width = cell.width -| 2 * cell_padding,
            .height = cell.height -| (header_height + cell_padding),
        };
    }

    /// The box of the window at `position` in cell `cell`: its place on
    /// the monitor scaled into the cell, kept inside the cell.
    pub fn windowRect(self: Layout, contents: *const Contents, cell: usize, position: usize) Rect {
        const content = self.contentOf(cell);
        const area = contents.area;
        if (area.width <= 0 or area.height <= 0) return content;
        const box = contents.windowAt(cell, position).geometry;
        const scaled = Rect{
            .x = content.x + scale(box.x - area.x, content.width, area.width),
            .y = content.y + scale(box.y - area.y, content.height, area.height),
            .width = @intCast(@max(scale(box.width, content.width, area.width), min_window_side)),
            .height = @intCast(@max(scale(box.height, content.height, area.height), min_window_side)),
        };
        return clampInto(scaled, content);
    }

    /// What the point `x`, `y` is over. Windows drawn later lie on top, so
    /// they are tried first.
    pub fn hitAt(self: Layout, contents: *const Contents, x: f64, y: f64) Hit {
        if (!paint_kit.rectContains(self.panel, x, y)) return .outside;
        for (self.cells, 0..) |cell, index| {
            if (!paint_kit.rectContains(cell, x, y)) continue;
            var position = contents.cells[index].count;
            while (position > 0) {
                position -= 1;
                if (paint_kit.rectContains(self.windowRect(contents, index, position), x, y)) {
                    return .{ .window = .{ .cell = index, .position = position } };
                }
            }
            return .{ .cell = index };
        }
        return .panel;
    }
};

const Shape = struct { width: u32, height: u32 };

fn areaShape(area: Geometry, surface_width: u32, surface_height: u32) Shape {
    if (area.width > 0 and area.height > 0) return .{ .width = @intCast(area.width), .height = @intCast(area.height) };
    return .{ .width = @max(surface_width, 1), .height = @max(surface_height, 1) };
}

// `value` monitor pixels in cell pixels, for a cell side of `side` standing
// for `whole` monitor pixels.
fn scale(value: i32, side: u32, whole: i32) i32 {
    const scaled = @divTrunc(@as(i64, value) * side, whole);
    return @intCast(std.math.clamp(scaled, std.math.minInt(i32), std.math.maxInt(i32)));
}

// Moves and shrinks `rect` so it lies inside `bounds`.
fn clampInto(rect: Rect, bounds: Rect) Rect {
    const width = @min(rect.width, bounds.width);
    const height = @min(rect.height, bounds.height);
    const max_x = bounds.x + @as(i32, @intCast(bounds.width - width));
    const max_y = bounds.y + @as(i32, @intCast(bounds.height - height));
    return .{
        .x = std.math.clamp(rect.x, bounds.x, max_x),
        .y = std.math.clamp(rect.y, bounds.y, max_y),
        .width = width,
        .height = height,
    };
}

const testing = std.testing;
const full_hd = Geometry{ .width = 1920, .height = 1080 };

test "the grid is centred, three by three, with cells shaped like the monitor" {
    const layout = Layout.compute(1280, 720, 3, full_hd);
    try testing.expectEqual(@as(i32, 1280 / 2), layout.panel.x + @as(i32, @intCast(layout.panel.width / 2)));
    try testing.expectEqual(layout.cells[0].y, layout.cells[2].y);
    try testing.expect(layout.cells[3].y > layout.cells[0].y);
    try testing.expectEqual(layout.cells[0].x, layout.cells[3].x);
    const content = layout.contentOf(0);
    // 16:9 within a pixel of rounding.
    try testing.expect(@abs(@as(i64, content.width) * 9 - @as(i64, content.height) * 16) <= 16);
    const last = layout.cells[8];
    try testing.expect(last.y + @as(i32, @intCast(last.height)) <= layout.panel.y + @as(i32, @intCast(layout.panel.height)));
}

test "column counts past the tag count are kept to one row" {
    const layout = Layout.compute(1280, 720, 20, full_hd);
    try testing.expectEqual(@as(usize, 9), layout.columns);
    try testing.expectEqual(layout.cells[0].y, layout.cells[8].y);
}

test "windows are scaled into the cell and kept inside it" {
    var contents: Contents = .{};
    try overview_contents.testContents(&contents);
    const layout = Layout.compute(1280, 720, 3, full_hd);
    const content = layout.contentOf(0);
    const left = layout.windowRect(&contents, 0, 0);
    const right = layout.windowRect(&contents, 0, 1);
    try testing.expectEqual(content.x, left.x);
    try testing.expect(right.x > left.x);
    try testing.expect(@abs(@as(i64, left.width) - content.width / 2) <= 1);
    const floating = layout.windowRect(&contents, 4, 1);
    try testing.expect(floating.x > content.x and floating.width < content.width);
}

test "a point finds a window, a cell, the panel or the backdrop" {
    var contents: Contents = .{};
    try overview_contents.testContents(&contents);
    const layout = Layout.compute(1280, 720, 3, full_hd);
    const right = layout.windowRect(&contents, 0, 1);
    const hit = layout.hitAt(&contents, @floatFromInt(right.x + 4), @floatFromInt(right.y + 4));
    try testing.expectEqual(Hit{ .window = .{ .cell = 0, .position = 1 } }, hit);
    const empty = layout.contentOf(2);
    try testing.expectEqual(Hit{ .cell = 2 }, layout.hitAt(&contents, @floatFromInt(empty.x + 4), @floatFromInt(empty.y + 4)));
    try testing.expectEqual(Hit.panel, layout.hitAt(&contents, @floatFromInt(layout.panel.x + 2), @floatFromInt(layout.panel.y + 2)));
    try testing.expectEqual(Hit.outside, layout.hitAt(&contents, 2, 2));
}

test "the floating window on top is hit before the one under it" {
    var contents: Contents = .{};
    try overview_contents.testContents(&contents);
    const layout = Layout.compute(1280, 720, 3, full_hd);
    const floating = layout.windowRect(&contents, 4, 1);
    const hit = layout.hitAt(&contents, @floatFromInt(floating.x + 2), @floatFromInt(floating.y + 2));
    try testing.expectEqual(Hit{ .window = .{ .cell = 4, .position = 1 } }, hit);
}
