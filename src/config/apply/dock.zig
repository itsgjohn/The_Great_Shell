// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the `pinned` list of `[dock]`; its other keys come from the
//! catalog. Returns false for a key it does not handle.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");
const apply = @import("../apply.zig");
const test_kit = @import("test_kit.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Applies the `pinned` list of `[dock]`; the other keys come from the catalog.
pub fn applyDock(target: *schema.Dock, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    if (!std.mem.eql(u8, entry.key, "pinned")) return false;
    target.pinned = try parsePinned(entry.value, diagnostic);
    return true;
}

fn parsePinned(text: []const u8, diagnostic: *Diagnostic) ValueError!schema.PinList {
    var list = schema.PinList{};
    var ids = ini_reader.splitList(text);
    while (ids.next()) |id| {
        const name = try value_parser.parseName(id, diagnostic);
        list.append(name) catch return value_parser.fail(diagnostic, "too many pinned apps");
    }
    return list;
}

test "the dock section is applied and checked" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[dock]\nenabled = true\nedge = left\nicon_size = 48\npinned = foot, firefox\nreserve = true\nauto_hide = true\n",
        &diagnostic,
        collector.sink(),
    );
    try std.testing.expectEqual(@as(usize, 0), collector.count);
    const dock = config.dock;
    try std.testing.expect(dock.enabled and dock.reserve and dock.auto_hide);
    try std.testing.expectEqual(schema.DockEdge.left, dock.edge);
    try std.testing.expectEqual(@as(u32, 48), dock.icon_size);
    try std.testing.expectEqual(@as(usize, 2), dock.pinned.slice().len);
    try std.testing.expectEqualStrings("firefox", dock.pinned.slice()[1].slice());
}
