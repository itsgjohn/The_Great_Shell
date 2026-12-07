// SPDX-License-Identifier: GPL-3.0-or-later
//! The dock's right-click menu: which entries an item gets (New window,
//! Pin or Unpin, and Close only while it runs), their labels, the box they
//! need and which row the pointer is over. Pure, so it is tested alone.

const std = @import("std");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const Size = @import("dock_layout.zig").Size;

const Rect = shapes.Rect;

/// One menu entry.
pub const Entry = enum {
    new_window,
    pin,
    unpin,
    close,

    /// The text of the row.
    pub fn label(self: Entry) []const u8 {
        return switch (self) {
            .new_window => "New window",
            .pin => "Pin",
            .unpin => "Unpin",
            .close => "Close",
        };
    }
};

/// Most entries an item can have.
pub const max_entries = 3;
/// Width of the menu box and height of one row.
pub const box_width = 160;
pub const row_height = 32;
/// Space between the box's border and the rows.
pub const box_padding = 6;
/// Space before a row's text.
pub const text_inset = 12;
/// Corner radius of the box and a hovered row.
pub const box_radius = 12;
pub const row_radius = 8;

/// The entries of one menu, in order.
pub const Entries = struct {
    items: [max_entries]Entry = undefined,
    len: usize = 0,

    /// The entries as a slice.
    pub fn slice(self: *const Entries) []const Entry {
        return self.items[0..self.len];
    }

    fn add(self: *Entries, entry: Entry) void {
        self.items[self.len] = entry;
        self.len += 1;
    }
};

/// The entries for an item that is `pinned` and has `running` windows.
pub fn entriesFor(pinned: bool, running: bool) Entries {
    var entries = Entries{};
    entries.add(.new_window);
    entries.add(if (pinned) .unpin else .pin);
    if (running) entries.add(.close);
    return entries;
}

/// The box `count` rows need.
pub fn boxSize(count: usize) Size {
    const rows: u32 = @intCast(count);
    return .{ .width = box_width, .height = 2 * box_padding + rows * row_height };
}

/// Row `index` inside `box`.
pub fn rowRect(box: Rect, index: usize) Rect {
    const top = box.y + box_padding + @as(i32, @intCast(index * row_height));
    return .{ .x = box.x + box_padding, .y = top, .width = box.width - 2 * box_padding, .height = row_height };
}

/// The row of `count` under `x`, `y`, or null.
pub fn rowAt(box: Rect, count: usize, x: f64, y: f64) ?usize {
    for (0..count) |index| {
        if (paint_kit.rectContains(rowRect(box, index), x, y)) return index;
    }
    return null;
}

const testing = std.testing;

test "a running pinned app can be unpinned and closed" {
    const entries = entriesFor(true, true);
    try testing.expectEqualSlices(Entry, &.{ .new_window, .unpin, .close }, entries.slice());
}

test "an app that is not running has no Close" {
    const entries = entriesFor(false, false);
    try testing.expectEqualSlices(Entry, &.{ .new_window, .pin }, entries.slice());
    try testing.expectEqualStrings("Pin", entries.slice()[1].label());
}

test "rows stack inside the box and are found by the pointer" {
    const size = boxSize(3);
    try testing.expectEqual(@as(u32, 2 * box_padding + 3 * row_height), size.height);
    const box = Rect{ .x = 100, .y = 0, .width = size.width, .height = size.height };
    try testing.expectEqual(@as(?usize, 0), rowAt(box, 3, 120, 10));
    try testing.expectEqual(@as(?usize, 2), rowAt(box, 3, 120, 6 + 64 + 5));
    try testing.expectEqual(@as(?usize, null), rowAt(box, 3, 120, 2));
    try testing.expectEqual(@as(?usize, null), rowAt(box, 3, 90, 10));
}
