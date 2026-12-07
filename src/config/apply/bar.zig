// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the bar sections of `shell.conf`: `[bar]` and the sections of
//! single bar modules (`[clock]`, `[tray]`). Each function returns false for
//! a key the section lacks.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Applies one `[bar]` key.
pub fn applyBar(target: *schema.Bar, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "position")) {
        target.position = try value_parser.parseEnum(schema.BarPosition, value, diagnostic);
    } else if (std.mem.eql(u8, key, "height")) {
        target.height = try value_parser.parseInt(value, schema.min_bar_height, schema.max_bar_height, diagnostic);
    } else if (std.mem.eql(u8, key, "left")) {
        target.left = try value_parser.parseModuleList(value, diagnostic);
    } else if (std.mem.eql(u8, key, "center")) {
        target.center = try value_parser.parseModuleList(value, diagnostic);
    } else if (std.mem.eql(u8, key, "right")) {
        target.right = try value_parser.parseModuleList(value, diagnostic);
    } else if (std.mem.eql(u8, key, "label_icon")) {
        target.label_icon = try value_parser.parseName(value, diagnostic);
    } else if (std.mem.eql(u8, key, "popouts")) {
        target.popouts = try value_parser.parseBool(value, diagnostic);
    } else return false;
    return true;
}

/// Applies one `[clock]` key.
pub fn applyClock(target: *schema.Clock, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    if (!std.mem.eql(u8, entry.key, "seconds")) return false;
    target.seconds = try value_parser.parseBool(entry.value, diagnostic);
    return true;
}

/// Applies one `[tray]` key.
pub fn applyTray(target: *schema.Tray, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    if (!std.mem.eql(u8, entry.key, "icon_theme")) return false;
    target.icon_theme = try value_parser.parseName(entry.value, diagnostic);
    return true;
}

test "bar module sections only know their own keys" {
    var diagnostic = Diagnostic{};
    var clock = schema.Clock{};
    try std.testing.expect(try applyClock(&clock, .{ .line_number = 1, .section = "clock", .key = "seconds", .value = "true" }, &diagnostic));
    try std.testing.expect(clock.seconds);
    var tray = schema.Tray{};
    try std.testing.expect(!try applyTray(&tray, .{ .line_number = 2, .section = "tray", .key = "seconds", .value = "true" }, &diagnostic));
}
