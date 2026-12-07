// SPDX-License-Identifier: GPL-3.0-or-later
//! Reads the generated palette file (`colors.json`, written by matugen) and
//! turns it into colour overrides for the palette. Pure text work: the
//! caller reads the file.

const std = @import("std");
const theme = @import("../theme.zig");
const role_key = @import("role_key.zig");

/// Longest role name (`on_secondary_container`) with room to spare.
const max_role_name_bytes = 48;

/// Why a file's text could not be used.
pub const ReadError = error{ InvalidJson, NotAnObject, OutOfMemory };

/// The colours a file sets, by role index; roles the file does not name
/// stay null so the layer below shows through.
pub const Overrides = struct {
    colours: [theme.role_count]?theme.Rgb = @splat(null),

    /// How many roles the file set.
    pub fn count(self: *const Overrides) usize {
        var total: usize = 0;
        for (self.colours) |colour| {
            if (colour != null) total += 1;
        }
        return total;
    }

    /// Puts every override on `palette` except the roles in `pinned`, which
    /// the user set by hand in `[theme]`.
    pub fn applyTo(self: *const Overrides, palette: *theme.Palette, pinned: theme.RoleSet) void {
        for (self.colours, 0..) |maybe_colour, index| {
            const colour = maybe_colour orelse continue;
            if (pinned.isSet(index)) continue;
            palette.setRoleAt(index, colour);
        }
    }
};

/// Reads the overrides from the JSON in `text`. Keys that are not roles and
/// values that are not `#rrggbb` are skipped. `allocator` is used only while
/// parsing.
pub fn parse(allocator: std.mem.Allocator, text: []const u8) ReadError!Overrides {
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, text, .{}) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return error.InvalidJson;
    };
    defer parsed.deinit();
    const object = switch (parsed.value) {
        .object => |object| object,
        else => return error.NotAnObject,
    };

    var overrides = Overrides{};
    var entries = object.iterator();
    while (entries.next()) |entry| {
        const value = switch (entry.value_ptr.*) {
            .string => |string| string,
            else => continue,
        };
        var name_buffer: [max_role_name_bytes]u8 = undefined;
        const name = role_key.toRoleName(&name_buffer, entry.key_ptr.*) orelse continue;
        const index = theme.Palette.roleIndex(name) orelse continue;
        overrides.colours[index] = theme.Rgb.parseHex(value) orelse continue;
    }
    return overrides;
}

test "roles are read by their camelCase names" {
    const text =
        \\{"surfaceContainer": "#108040", "onSurfaceVariant": "#aabbcc", "error": "#ff0000"}
    ;
    const overrides = try parse(std.testing.allocator, text);
    try std.testing.expectEqual(@as(usize, 3), overrides.count());
    var palette = theme.Palette{};
    overrides.applyTo(&palette, .empty);
    try std.testing.expectEqual(@as(u32, 0x108040), palette.surface_container.toXrgb());
    try std.testing.expectEqual(@as(u32, 0xaabbcc), palette.on_surface_variant.toXrgb());
    try std.testing.expectEqual(@as(u32, 0xff0000), palette.@"error".toXrgb());
}

test "unknown keys and non-string values are ignored" {
    const text =
        \\{"color0": "#000000", "background": "#111111", "primary": 5, "surfaceTint": "#123456", "scrim": "#010101"}
    ;
    const overrides = try parse(std.testing.allocator, text);
    try std.testing.expectEqual(@as(usize, 1), overrides.count());
}

test "bad colours are skipped and the others kept" {
    const text =
        \\{"primary": "red", "secondary": "#12345", "tertiary": "#102030"}
    ;
    const overrides = try parse(std.testing.allocator, text);
    try std.testing.expectEqual(@as(usize, 1), overrides.count());
    try std.testing.expect(overrides.colours[theme.Palette.roleIndex("tertiary").?] != null);
}

test "invalid or truncated JSON is an error" {
    try std.testing.expectError(error.InvalidJson, parse(std.testing.allocator, "{\"primary\": \"#10"));
    try std.testing.expectError(error.InvalidJson, parse(std.testing.allocator, ""));
}

test "JSON that is not an object is an error" {
    try std.testing.expectError(error.NotAnObject, parse(std.testing.allocator, "[1, 2]"));
}

test "pinned roles keep the colour the config gave" {
    const overrides = try parse(std.testing.allocator, "{\"primary\": \"#102030\", \"secondary\": \"#203040\"}");
    var palette = theme.Palette{};
    const pinned_colour = theme.Rgb{ .red = 1, .green = 2, .blue = 3 };
    palette.primary = pinned_colour;
    var pinned = theme.RoleSet.empty;
    pinned.set(theme.Palette.roleIndex("primary").?);
    overrides.applyTo(&palette, pinned);
    try std.testing.expectEqual(pinned_colour, palette.primary);
    try std.testing.expectEqual(@as(u32, 0x203040), palette.secondary.toXrgb());
}
