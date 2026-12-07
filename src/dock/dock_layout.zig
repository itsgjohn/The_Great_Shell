// SPDX-License-Identifier: GPL-3.0-or-later
//! Where things go on the dock: the plate's size for a number of items, each
//! item's cell and icon, its indicator dots, and the boxes of the tooltip and
//! menu, which live on their own surfaces centred on the same edge as the
//! dock. Pure arithmetic, so it is tested without a compositor.

const std = @import("std");
const shapes = @import("../draw/shapes.zig");
const schema = @import("../config/schema.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");

const Rect = shapes.Rect;
pub const Edge = schema.DockEdge;

/// Space around an icon inside its cell; the indicator dots sit in it.
pub const item_padding = 6;
/// Space between the plate's border and the cells.
pub const plate_padding = 6;
/// Space between two cells.
pub const item_gap = 4;
/// Corner radius of the plate and of a hovered cell.
pub const plate_radius = 18;
pub const cell_radius = 12;
/// Space between the plate and the screen edge.
pub const edge_margin = 6;
/// Side of an indicator dot, the space between two, and their distance
/// from the cell's screen-side border.
pub const dot_side = 4;
pub const dot_gap = 3;
pub const dot_inset = 1;
/// Space between the plate and a tooltip or menu.
pub const popup_gap = 6;
/// The tooltip and menu surfaces reach this far past each end of the dock,
/// so a box over the first or last item still fits.
pub const popup_overhang = 200;

/// A width and height in pixels.
pub const Size = struct { width: u32, height: u32 };

/// The dock for `count` items of `icon_size` on `edge`.
pub const Layout = struct {
    edge: Edge,
    icon_size: u32,
    count: usize,

    /// Side of one square cell.
    pub fn cellSide(self: Layout) u32 {
        return self.icon_size + 2 * item_padding;
    }

    /// Plate size across the edge.
    pub fn thickness(self: Layout) u32 {
        return self.cellSide() + 2 * plate_padding;
    }

    /// Plate size along the edge.
    pub fn length(self: Layout) u32 {
        const count: u32 = @intCast(self.count);
        if (count == 0) return 2 * plate_padding;
        return 2 * plate_padding + count * self.cellSide() + (count - 1) * item_gap;
    }

    /// True when the dock lies along the bottom edge.
    pub fn horizontal(self: Layout) bool {
        return self.edge == .bottom;
    }

    /// The dock surface's size; the plate fills it.
    pub fn surfaceSize(self: Layout) Size {
        return self.alongAcross(self.length(), self.thickness());
    }

    /// The cell of item `index`, in surface pixels.
    pub fn cellRect(self: Layout, index: usize) Rect {
        const along: i32 = @intCast(self.cellStart(index));
        const side = self.cellSide();
        if (self.horizontal()) return .{ .x = along, .y = plate_padding, .width = side, .height = side };
        return .{ .x = plate_padding, .y = along, .width = side, .height = side };
    }

    /// The icon square of item `index`.
    pub fn iconRect(self: Layout, index: usize) Rect {
        const cell = self.cellRect(index);
        return .{ .x = cell.x + item_padding, .y = cell.y + item_padding, .width = self.icon_size, .height = self.icon_size };
    }

    /// Dot `dot` of `dots` under item `index`, on the cell's screen side.
    pub fn dotRect(self: Layout, index: usize, dot: usize, dots: usize) Rect {
        const cell = self.cellRect(index);
        const row_length: i32 = @intCast(dots * dot_side + (dots -| 1) * dot_gap);
        const along_offset = @divTrunc(@as(i32, @intCast(self.cellSide())) - row_length, 2) + @as(i32, @intCast(dot * (dot_side + dot_gap)));
        const far_side = @as(i32, @intCast(self.cellSide())) - dot_side - dot_inset;
        return switch (self.edge) {
            .bottom => .{ .x = cell.x + along_offset, .y = cell.y + far_side, .width = dot_side, .height = dot_side },
            .left => .{ .x = cell.x + dot_inset, .y = cell.y + along_offset, .width = dot_side, .height = dot_side },
            .right => .{ .x = cell.x + far_side, .y = cell.y + along_offset, .width = dot_side, .height = dot_side },
        };
    }

    /// The item under `x`, `y` on the dock surface, or null.
    pub fn itemAt(self: Layout, x: f64, y: f64) ?usize {
        for (0..self.count) |index| {
            if (paint_kit.rectContains(self.cellRect(index), x, y)) return index;
        }
        return null;
    }

    /// Length of a tooltip or menu surface along the edge.
    pub fn popupLength(self: Layout) u32 {
        return self.length() + 2 * popup_overhang;
    }

    /// Distance from the screen edge to a tooltip or menu surface.
    pub fn popupMargin(self: Layout) i32 {
        return @intCast(edge_margin + self.thickness() + popup_gap);
    }

    /// A popup surface's size for a box of `box` pixels.
    pub fn popupSize(self: Layout, box: Size) Size {
        if (self.horizontal()) return .{ .width = self.popupLength(), .height = box.height };
        return .{ .width = box.width, .height = self.popupLength() };
    }

    /// Where a `box` centred on item `index` sits on its popup surface,
    /// kept inside the surface.
    pub fn popupBox(self: Layout, index: usize, box: Size) Rect {
        const centre = popup_overhang + self.cellStart(index) + self.cellSide() / 2;
        const box_along = if (self.horizontal()) box.width else box.height;
        const highest_start = self.popupLength() -| box_along;
        const start: i32 = @intCast(@min(centre -| box_along / 2, highest_start));
        if (self.horizontal()) return .{ .x = start, .y = 0, .width = box.width, .height = box.height };
        return .{ .x = 0, .y = start, .width = box.width, .height = box.height };
    }

    fn cellStart(self: Layout, index: usize) u32 {
        const position: u32 = @intCast(index);
        return plate_padding + position * (self.cellSide() + item_gap);
    }

    fn alongAcross(self: Layout, along: u32, across: u32) Size {
        if (self.horizontal()) return .{ .width = along, .height = across };
        return .{ .width = across, .height = along };
    }
};

const testing = std.testing;

test "a bottom dock is as long as its cells and as thick as one" {
    const layout = Layout{ .edge = .bottom, .icon_size = 40, .count = 3 };
    try testing.expectEqual(@as(u32, 52), layout.cellSide());
    try testing.expectEqual(Size{ .width = 6 + 3 * 52 + 2 * 4 + 6, .height = 64 }, layout.surfaceSize());
    try testing.expectEqual(Rect{ .x = 62, .y = 6, .width = 52, .height = 52 }, layout.cellRect(1));
    try testing.expectEqual(Rect{ .x = 68, .y = 12, .width = 40, .height = 40 }, layout.iconRect(1));
}

test "a side dock stands upright" {
    const layout = Layout{ .edge = .left, .icon_size = 40, .count = 2 };
    try testing.expectEqual(Size{ .width = 64, .height = 6 + 2 * 52 + 4 + 6 }, layout.surfaceSize());
    try testing.expectEqual(Rect{ .x = 6, .y = 62, .width = 52, .height = 52 }, layout.cellRect(1));
}

test "the pointer finds the item under it, not the gaps" {
    const layout = Layout{ .edge = .bottom, .icon_size = 40, .count = 2 };
    try testing.expectEqual(@as(?usize, 0), layout.itemAt(10, 30));
    try testing.expectEqual(@as(?usize, 1), layout.itemAt(70, 30));
    try testing.expectEqual(@as(?usize, null), layout.itemAt(59, 30));
    try testing.expectEqual(@as(?usize, null), layout.itemAt(10, 2));
}

test "dots sit centred on the screen side of the cell" {
    const layout = Layout{ .edge = .bottom, .icon_size = 40, .count = 1 };
    const one = layout.dotRect(0, 0, 1);
    try testing.expectEqual(@as(i32, 6 + 24), one.x);
    try testing.expectEqual(@as(i32, 6 + 52 - 4 - 1), one.y);
    const right = Layout{ .edge = .right, .icon_size = 40, .count = 1 };
    try testing.expectEqual(@as(i32, 6 + 47), right.dotRect(0, 1, 2).x);
}

test "a popup box is centred on its item and kept on the surface" {
    const layout = Layout{ .edge = .bottom, .icon_size = 40, .count = 1 };
    const box = layout.popupBox(0, .{ .width = 100, .height = 30 });
    try testing.expectEqual(@as(i32, popup_overhang + 6 + 26 - 50), box.x);
    const wide = layout.popupBox(0, .{ .width = 10_000, .height = 30 });
    try testing.expectEqual(@as(i32, 0), wide.x);
    try testing.expectEqual(@as(i32, 6 + 64 + 6), layout.popupMargin());
}
