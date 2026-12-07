// SPDX-License-Identifier: GPL-3.0-or-later
//! The `[controls]` section: the control centre, a panel that slides in from
//! a screen edge with the sections and quick toggles the config lists, in
//! the order it lists them. Off by default: then nothing is created.

const std = @import("std");
const common = @import("common.zig");

const Path = common.Path;

/// Smallest and largest panel width in pixels.
pub const min_controls_width = 280;
pub const max_controls_width = 800;

/// The blocks the panel can show, top to bottom in the configured order.
pub const ControlsSection = enum { header, toggles, levels, connections, media, notifications };

/// The quick toggles the `toggles` section can show.
pub const QuickToggle = enum { wifi, bluetooth, dnd, idle_inhibit };

/// The screen edge the panel sticks to.
pub const ControlsEdge = enum { right, left };

/// An ordered list of distinct names of the enum `Item`, so it never needs
/// more room than `Item` has names. Used for the section and toggle lists.
pub fn EnumList(comptime Item: type) type {
    return struct {
        const Self = @This();
        /// Each name at most once, so this many always fit.
        pub const capacity = @typeInfo(Item).@"enum".field_names.len;

        items: [capacity]Item = undefined,
        len: usize = 0,

        /// Builds a list from `items`; used for the defaults and in tests.
        pub fn of(comptime items: []const Item) Self {
            var list = Self{};
            for (items) |item| _ = list.append(item);
            return list;
        }

        /// Adds `item` at the end. False (and nothing changes) when it is
        /// already listed.
        pub fn append(self: *Self, item: Item) bool {
            if (self.contains(item)) return false;
            self.items[self.len] = item;
            self.len += 1;
            return true;
        }

        /// True when `item` is listed.
        pub fn contains(self: *const Self, item: Item) bool {
            return std.mem.indexOfScalar(Item, self.slice(), item) != null;
        }

        /// The items in order.
        pub fn slice(self: *const Self) []const Item {
            return self.items[0..self.len];
        }
    };
}

/// The ordered sections of the panel.
pub const SectionList = EnumList(ControlsSection);
/// The ordered quick toggles of the `toggles` section.
pub const ToggleList = EnumList(QuickToggle);

/// The control centre. Off by default: then nothing is created and the
/// `controls` commands reply `disabled`.
pub const Controls = struct {
    enabled: bool = false,
    edge: ControlsEdge = .right,
    /// Panel width in pixels.
    width: u32 = 380,
    /// Sections shown, top to bottom; one left out is not drawn and nothing
    /// for it is opened.
    sections: SectionList = SectionList.of(&.{ .header, .toggles, .levels, .connections, .media, .notifications }),
    /// Quick toggles shown in the `toggles` section, in order.
    toggles: ToggleList = ToggleList.of(&.{ .wifi, .bluetooth, .dnd, .idle_inhibit }),
    /// Program (with arguments) the header's settings button runs; empty
    /// hides the button.
    settings_command: Path = .{},
};

test "the control centre is off by default with every section and toggle" {
    const controls = Controls{};
    try std.testing.expect(!controls.enabled);
    try std.testing.expectEqual(ControlsEdge.right, controls.edge);
    try std.testing.expectEqual(@as(u32, 380), controls.width);
    try std.testing.expectEqual(SectionList.capacity, controls.sections.len);
    try std.testing.expectEqual(ControlsSection.header, controls.sections.slice()[0]);
    try std.testing.expectEqual(ToggleList.capacity, controls.toggles.len);
}

test "an enum list keeps order and holds each name once" {
    var list = SectionList{};
    try std.testing.expect(list.append(.media));
    try std.testing.expect(list.append(.header));
    try std.testing.expect(!list.append(.media));
    try std.testing.expectEqualSlices(ControlsSection, &.{ .media, .header }, list.slice());
    try std.testing.expect(list.contains(.header) and !list.contains(.levels));
}
