// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the simple keys of `shell.conf` from the settings catalog: the
//! catalog entry gives the kind and range, its target gives the field. So a
//! simple key's name and range are written once, in the catalog.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");
const catalog = @import("../../settings/catalog.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Sets the field of `entry` through its catalog target. False when the
/// catalog has no target for the key: an unknown key, or one with
/// hand-written apply code.
pub fn applyFromCatalog(config: *schema.Config, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const setting = catalog.find(entry.section, entry.key) orelse return false;
    const value = entry.value;
    switch (setting.target) {
        .none => return false,
        .toggle => |field| field(config).* = try value_parser.parseBool(value, diagnostic),
        .int => |field| {
            // catalog_test checks that an int target always has an int kind.
            const range = setting.kind.int;
            field(config).* = try value_parser.parseInt(value, range.min, range.max, diagnostic);
        },
        .float => |field| {
            const range = setting.kind.float;
            field(config).* = try value_parser.parseDecimal(value, range.min, range.max, diagnostic);
        },
        .choice => |set| {
            if (!set(config, value)) return value_parser.fail(diagnostic, value_parser.not_allowed_name);
        },
        .text => |field| field(config).* = try value_parser.parseName(value, diagnostic),
        .path => |field| field(config).* = try value_parser.parsePath(value, diagnostic),
    }
    return true;
}

fn entryOf(section: []const u8, key: []const u8, value: []const u8) Entry {
    return .{ .line_number = 1, .section = section, .key = key, .value = value };
}

test "simple keys are set through the catalog" {
    var config = schema.Config{};
    var diagnostic = Diagnostic{};
    try std.testing.expect(try applyFromCatalog(&config, entryOf("bar", "height", "48"), &diagnostic));
    try std.testing.expect(try applyFromCatalog(&config, entryOf("bar", "position", "bottom"), &diagnostic));
    try std.testing.expect(try applyFromCatalog(&config, entryOf("bar", "label_icon", "home"), &diagnostic));
    try std.testing.expect(try applyFromCatalog(&config, entryOf("bar", "popouts", "false"), &diagnostic));
    try std.testing.expectEqual(@as(u32, 48), config.bar.height);
    try std.testing.expectEqual(schema.BarPosition.bottom, config.bar.position);
    try std.testing.expectEqualStrings("home", config.bar.label_icon.slice());
    try std.testing.expect(!config.bar.popouts);
}

test "values outside the catalog range or names are refused" {
    var config = schema.Config{};
    var diagnostic = Diagnostic{};
    try std.testing.expectError(error.InvalidValue, applyFromCatalog(&config, entryOf("bar", "height", "129"), &diagnostic));
    try std.testing.expectEqualStrings("number is out of range", diagnostic.message);
    try std.testing.expectError(error.InvalidValue, applyFromCatalog(&config, entryOf("bar", "position", "left"), &diagnostic));
    try std.testing.expectEqualStrings(value_parser.not_allowed_name, diagnostic.message);
}

test "unknown and hand-written keys are left to the caller" {
    var config = schema.Config{};
    var diagnostic = Diagnostic{};
    try std.testing.expect(!try applyFromCatalog(&config, entryOf("bar", "colour", "blue"), &diagnostic));
    try std.testing.expect(!try applyFromCatalog(&config, entryOf("bar", "left", "tags"), &diagnostic));
    try std.testing.expect(!try applyFromCatalog(&config, entryOf("mystery", "height", "48"), &diagnostic));
    try std.testing.expectEqualDeep(schema.Config{}, config);
}
