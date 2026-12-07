// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the look-and-feel sections of `shell.conf`: `[theme]` and
//! `[animation]`. Each function returns false for a key the section lacks.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");
const theme = @import("../../theme.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Applies one `[theme]` key: the colour source, the colours file, the icon
/// font, or a colour role (which also pins the role against the file).
pub fn applyTheme(target: *schema.Theme, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    if (std.mem.eql(u8, key, "source")) {
        target.source = try value_parser.parseEnum(schema.ThemeSource, entry.value, diagnostic);
    } else if (std.mem.eql(u8, key, "colors_file")) {
        target.colors_file = try value_parser.parsePath(entry.value, diagnostic);
    } else if (std.mem.eql(u8, key, "icon_font")) {
        target.icon_font = try value_parser.parseName(entry.value, diagnostic);
    } else {
        // Every other key names a colour role. Checked first, so a typo in a
        // role name warns instead of rejecting the file over its value.
        if (!theme.Palette.hasRole(key)) return false;
        const colour = try value_parser.parseColour(entry.value, diagnostic);
        _ = target.palette.setRole(key, colour);
        target.pinned_roles.set(theme.Palette.roleIndex(key).?);
    }
    return true;
}

/// Applies one `[animation]` key.
pub fn applyAnimation(target: *schema.Animation, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(entry.value, diagnostic);
    } else if (std.mem.eql(u8, key, "duration_scale")) {
        target.duration_scale = try value_parser.parseDecimal(entry.value, schema.min_animation_duration_scale, schema.max_animation_duration_scale, diagnostic);
    } else return false;
    return true;
}

test "a theme role key pins the role, other keys do not exist" {
    var diagnostic = Diagnostic{};
    var target = schema.Theme{};
    try std.testing.expect(try applyTheme(&target, .{ .line_number = 1, .section = "theme", .key = "primary", .value = "#102030" }, &diagnostic));
    try std.testing.expect(target.pinned_roles.isSet(theme.Palette.roleIndex("primary").?));
    try std.testing.expect(!try applyTheme(&target, .{ .line_number = 2, .section = "theme", .key = "bogus", .value = "#102030" }, &diagnostic));
}
