// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the clipboard panel's parts sit: the launcher's panel, search field
//! and rows, plus a star and a delete control at the right end of each row.
//! Also says what a pointer position is over. Pure geometry.

const std = @import("std");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const launcher_layout = @import("../launcher/launcher_layout.zig");

const Rect = shapes.Rect;

/// The same panel, field and row placement as the launcher.
pub const Layout = launcher_layout.Layout;

/// Side of the star and delete controls.
pub const control_side = 28;
/// Space between a row's right edge and its last control, and between the
/// two controls.
const control_gap = 6;

/// What a pointer position is over.
pub const Hit = union(enum) {
    /// The dimmed backdrop: a click closes the panel.
    outside,
    /// The panel but no row.
    panel,
    /// The row with this index among the shown rows.
    row: usize,
    /// The star control of this row.
    star: usize,
    /// The delete control of this row.
    delete: usize,
};

/// The delete control inside `row`.
pub fn deleteRect(row: Rect) Rect {
    const right = row.x + @as(i32, @intCast(row.width));
    return controlRect(row, right - control_gap - control_side);
}

/// The star control inside `row`, left of the delete control.
pub fn starRect(row: Rect) Rect {
    return controlRect(row, deleteRect(row).x - control_gap - control_side);
}

fn controlRect(row: Rect, x: i32) Rect {
    const top = row.y + @as(i32, @intCast((row.height - control_side) / 2));
    return .{ .x = x, .y = top, .width = control_side, .height = control_side };
}

/// What the point `x`, `y` is over on `layout`.
pub fn hitAt(layout: Layout, x: f64, y: f64) Hit {
    const hit = layout.hitAt(x, y);
    const index = switch (hit) {
        .outside => return .outside,
        .panel => return .panel,
        .row => |index| index,
    };
    const area = layout.rowRect(index - layout.first_row);
    if (paint_kit.rectContains(deleteRect(area), x, y)) return .{ .delete = index };
    if (paint_kit.rectContains(starRect(area), x, y)) return .{ .star = index };
    return .{ .row = index };
}

const testing = std.testing;

test "the controls sit at the right end of a row" {
    const layout = Layout.compute(1280, 720, 560, 3, 0);
    const area = layout.rowRect(1);
    const delete = deleteRect(area);
    const star = starRect(area);
    try testing.expect(star.x + @as(i32, control_side) < delete.x);
    try testing.expect(delete.x + @as(i32, control_side) <= area.x + @as(i32, @intCast(area.width)));
}

test "a point finds a control, a row, the panel or the backdrop" {
    const layout = Layout.compute(1280, 720, 560, 3, 0);
    const area = layout.rowRect(1);
    const delete = deleteRect(area);
    const star = starRect(area);
    try testing.expectEqual(Hit{ .delete = 1 }, hitAt(layout, @floatFromInt(delete.x + 5), @floatFromInt(delete.y + 5)));
    try testing.expectEqual(Hit{ .star = 1 }, hitAt(layout, @floatFromInt(star.x + 5), @floatFromInt(star.y + 5)));
    try testing.expectEqual(Hit{ .row = 1 }, hitAt(layout, @floatFromInt(area.x + 20), @floatFromInt(area.y + 20)));
    try testing.expectEqual(Hit.panel, hitAt(layout, 640, 200));
    try testing.expectEqual(Hit.outside, hitAt(layout, 100, 600));
}
