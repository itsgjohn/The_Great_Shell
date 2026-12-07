// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns the camelCase colour names of the generated palette file
//! (`surfaceContainerHigh`) into the snake_case role names of the palette
//! (`surface_container_high`).

const std = @import("std");

/// Writes the snake_case form of `key` into `buffer` and returns it. Returns
/// null when it does not fit, which also means it cannot name a role.
pub fn toRoleName(buffer: []u8, key: []const u8) ?[]const u8 {
    var length: usize = 0;
    for (key) |character| {
        const is_upper = std.ascii.isUpper(character);
        const needed: usize = if (is_upper) 2 else 1;
        if (length + needed > buffer.len) return null;
        if (is_upper) {
            buffer[length] = '_';
            length += 1;
        }
        buffer[length] = std.ascii.toLower(character);
        length += 1;
    }
    return buffer[0..length];
}

test "camelCase becomes snake_case" {
    var buffer: [48]u8 = undefined;
    try std.testing.expectEqualStrings("surface_container_high", toRoleName(&buffer, "surfaceContainerHigh").?);
    try std.testing.expectEqualStrings("on_surface_variant", toRoleName(&buffer, "onSurfaceVariant").?);
}

test "a single word stays as it is" {
    var buffer: [48]u8 = undefined;
    try std.testing.expectEqualStrings("error", toRoleName(&buffer, "error").?);
    try std.testing.expectEqualStrings("color0", toRoleName(&buffer, "color0").?);
}

test "a key that does not fit gives null" {
    var buffer: [4]u8 = undefined;
    try std.testing.expectEqual(@as(?[]const u8, null), toRoleName(&buffer, "onSurface"));
}
