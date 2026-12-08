// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the colour role keys of `[theme]`; the other look-and-feel keys
//! come from the catalog. Returns false for a key the section lacks.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");
const theme = @import("../../theme.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Applies one `[theme]` colour role key (which also pins the role against
/// the colours file). Every other theme key is applied from the catalog.
pub fn applyTheme(target: *schema.Theme, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    // Checked first, so a typo in a role name warns instead of rejecting the
    // file over its value.
    if (!theme.Palette.hasRole(entry.key)) return false;
    const colour = try value_parser.parseColour(entry.value, diagnostic);
    _ = target.palette.setRole(entry.key, colour);
    target.pinned_roles.set(theme.Palette.roleIndex(entry.key).?);
    return true;
}

test "a theme role key pins the role, other keys do not exist" {
    var diagnostic = Diagnostic{};
    var target = schema.Theme{};
    try std.testing.expect(try applyTheme(&target, .{ .line_number = 1, .section = "theme", .key = "primary", .value = "#102030" }, &diagnostic));
    try std.testing.expect(target.pinned_roles.isSet(theme.Palette.roleIndex("primary").?));
    try std.testing.expect(!try applyTheme(&target, .{ .line_number = 2, .section = "theme", .key = "bogus", .value = "#102030" }, &diagnostic));
}
