// SPDX-License-Identifier: GPL-3.0-or-later
//! The focusable rows of one settings page, in order: one per setting, plus
//! for an ordered module list one row per item and an "add" row. Tab and
//! the arrow keys walk this list, and the layout gives each entry one row,
//! so the two always agree. Built from the catalog and the loaded config
//! (a list's rows depend on how many items it holds now).

const std = @import("std");
const catalog = @import("catalog.zig");
const schema = @import("../config/schema.zig");
const value_edit = @import("value_edit.zig");

/// Most rows a page can have; the theme page (every palette role) is the
/// longest, and a module list adds at most one row per module plus one.
pub const max_stops = 128;

/// Which part of a setting a row edits.
pub const Part = union(enum) {
    /// The setting's own control (its label, help and value).
    value,
    /// One item of an ordered module list.
    item: usize,
    /// The row that adds an item to an ordered module list.
    add,
};

/// One focusable row.
pub const Stop = struct {
    /// Index into the section's `settings`.
    setting: usize,
    part: Part,
};

/// The rows of one page.
pub const Stops = struct {
    items: [max_stops]Stop = undefined,
    len: usize = 0,

    /// The rows in order.
    pub fn slice(self: *const Stops) []const Stop {
        return self.items[0..self.len];
    }

    fn append(self: *Stops, stop: Stop) void {
        // `max_stops` covers the longest page; the test below checks it.
        if (self.len == max_stops) return;
        self.items[self.len] = stop;
        self.len += 1;
    }
};

/// The rows of `section` for the values in `config`.
pub fn build(section: *const catalog.Section, config: *const schema.Config) Stops {
    var stops = Stops{};
    for (section.settings, 0..) |setting, index| {
        stops.append(.{ .setting = index, .part = .value });
        if (setting.kind != .module_list) continue;
        var value = value_edit.ValueText{};
        var writer = value.writer();
        _ = catalog.valueText(config, section.name, setting.key, &writer) catch {};
        for (0..value_edit.itemCount(writer.buffered())) |item| {
            stops.append(.{ .setting = index, .part = .{ .item = item } });
        }
        stops.append(.{ .setting = index, .part = .add });
    }
    return stops;
}

test "a module list gets a row per item and an add row" {
    var config = schema.Config{};
    config.bar.right = schema.ModuleList.of(&.{ .clock, .tray });
    const stops = build(catalog.findSection("bar").?, &config);
    const bar_settings = catalog.findSection("bar").?.settings.len;
    // left (1 item), center (1 item), right (2 items), each with an add row.
    try std.testing.expectEqual(bar_settings + 1 + 1 + 2 + 3, stops.len);
    try std.testing.expectEqual(Part.value, stops.items[0].part);
    // Rows 9 to 12 are right's value, its two items and its add row.
    try std.testing.expectEqual(@as(usize, 5), stops.items[11].setting);
    try std.testing.expectEqual(@as(usize, 1), stops.items[11].part.item);
    try std.testing.expectEqual(Part.add, stops.items[12].part);
}

test "every page fits in the row capacity" {
    const config = schema.Config{};
    for (&catalog.sections) |*section| {
        try std.testing.expect(build(section, &config).len < max_stops);
    }
}
