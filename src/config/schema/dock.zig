// SPDX-License-Identifier: GPL-3.0-or-later
//! The `[dock]` section: an opt-in bar of app icons at a screen edge. Off by
//! default; then nothing is bound, indexed or drawn.

const std = @import("std");
const common = @import("common.zig");

const Name = common.Name;

/// Most apps the config can pin. The pins state file may hold more, but the
/// config list is only the starting point.
pub const max_pinned = 24;

/// Limits of `icon_size`, in pixels.
pub const min_icon_size = 16;
pub const max_icon_size = 128;

/// The screen edge the dock sits on.
pub const DockEdge = enum { bottom, left, right };

/// An ordered list of desktop ids (without `.desktop`) with a fixed capacity.
pub const PinList = struct {
    items: [max_pinned]Name = undefined,
    len: usize = 0,

    /// Adds an id at the end; fails when the list is full.
    pub fn append(self: *PinList, id: Name) error{ListFull}!void {
        if (self.len == max_pinned) return error.ListFull;
        self.items[self.len] = id;
        self.len += 1;
    }

    /// The ids in order.
    pub fn slice(self: *const PinList) []const Name {
        return self.items[0..self.len];
    }
};

/// The dock.
pub const Dock = struct {
    enabled: bool = false,
    edge: DockEdge = .bottom,
    /// Icon edge length in pixels.
    icon_size: u32 = 40,
    /// Desktop ids pinned at the start. The pins state file wins once the
    /// menu has pinned or unpinned something.
    pinned: PinList = .{},
    /// Reserve an exclusive zone so windows keep clear of the dock.
    reserve: bool = false,
    /// Slide off the screen when the pointer is away.
    auto_hide: bool = false,
};

test "the dock is off by default at the bottom with no pins" {
    const dock = Dock{};
    try std.testing.expect(!dock.enabled);
    try std.testing.expectEqual(DockEdge.bottom, dock.edge);
    try std.testing.expectEqual(@as(u32, 40), dock.icon_size);
    try std.testing.expectEqual(@as(usize, 0), dock.pinned.slice().len);
    try std.testing.expect(!dock.reserve and !dock.auto_hide);
}

test "a pin list refuses more than its capacity" {
    var list = PinList{};
    for (0..max_pinned) |_| try list.append(try Name.of("foot"));
    try std.testing.expectError(error.ListFull, list.append(try Name.of("foot")));
}
