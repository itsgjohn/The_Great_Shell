// SPDX-License-Identifier: GPL-3.0-or-later
//! What one area of the bar holds while it is measured and painted: the
//! items in order and the width of each.

const std = @import("std");
const layout = @import("layout.zig");
const BarModule = @import("../config/schema.zig").BarModule;

/// What one slot of an area draws: a module, or the label icon.
pub const Item = enum {
    icon,
    tags,
    title,
    clock,
    tray,
    audio,
    battery,
    network,
    bluetooth,
    music,
    controls,
    hidden,

    /// The module the item draws, or null for the label icon.
    pub fn module(self: Item) ?BarModule {
        return switch (self) {
            .icon, .hidden => null,
            .tags => .tags,
            .title => .title,
            .clock => .clock,
            .tray => .tray,
            .audio => .audio,
            .battery => .battery,
            .network => .network,
            .bluetooth => .bluetooth,
            .music => .music,
            .controls => .controls,
        };
    }
};

/// The items of one area and their widths; width 0 means not shown.
pub const AreaContent = struct {
    items: [layout.max_items]Item = undefined,
    widths: [layout.max_items]u32 = undefined,
    len: usize = 0,

    /// Appends `item` with its `width`; 0 hides it.
    pub fn add(self: *AreaContent, item: Item, width: u32) void {
        self.items[self.len] = item;
        self.widths[self.len] = width;
        self.len += 1;
    }

    /// The widths of the items so far, as `layout` takes them.
    pub fn widthSlice(self: *const AreaContent) []const u32 {
        return self.widths[0..self.len];
    }

    /// Sets the width of every slot holding `item`.
    pub fn setWidthOf(self: *AreaContent, item: Item, width: u32) void {
        for (self.items[0..self.len], self.widths[0..self.len]) |slot_item, *slot_width| {
            if (slot_item == item) slot_width.* = width;
        }
    }

    /// True when some slot holds `item`.
    pub fn holds(self: *const AreaContent, item: Item) bool {
        return std.mem.indexOfScalar(Item, self.items[0..self.len], item) != null;
    }
};

test "area content tracks items and their widths" {
    var content = AreaContent{};
    content.add(.tags, 10);
    content.add(.title, 0);
    content.setWidthOf(.title, 30);
    try std.testing.expect(content.holds(.title));
    try std.testing.expect(!content.holds(.clock));
    try std.testing.expectEqualSlices(u32, &.{ 10, 30 }, content.widthSlice());
}
