// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the module lists of `[bar]`; the simple bar keys and the
//! `[clock]` and `[tray]` sections come from the catalog. Returns false for a
//! key it does not handle.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Applies one `[bar]` module list key; the simple `[bar]` keys are applied
/// from the catalog (see `from_catalog.zig`).
pub fn applyBar(target: *schema.Bar, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "left")) {
        target.left = try value_parser.parseModuleList(value, diagnostic);
    } else if (std.mem.eql(u8, key, "center")) {
        target.center = try value_parser.parseModuleList(value, diagnostic);
    } else if (std.mem.eql(u8, key, "right")) {
        target.right = try value_parser.parseModuleList(value, diagnostic);
    } else return false;
    return true;
}

test "bar lists are applied and other bar keys are left to the catalog" {
    var diagnostic = Diagnostic{};
    var bar = schema.Bar{};
    try std.testing.expect(try applyBar(&bar, .{ .line_number = 1, .section = "bar", .key = "right", .value = "clock" }, &diagnostic));
    try std.testing.expectEqualSlices(schema.BarModule, &.{.clock}, bar.right.slice());
    try std.testing.expect(!try applyBar(&bar, .{ .line_number = 2, .section = "bar", .key = "height", .value = "40" }, &diagnostic));
}
