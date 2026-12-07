// SPDX-License-Identifier: GPL-3.0-or-later
//! Small value types the config sections share: fixed-capacity text for
//! names and paths, and an on/off switch. They own no memory, so a `Config`
//! can be copied freely.

const std = @import("std");

/// Longest font family or icon name a config value may hold, in bytes.
pub const max_name_length = 64;

/// A short piece of text kept inside the config, so `Config` owns no memory
/// and can be copied freely.
pub const Name = struct {
    // Zero-filled, so two equal names compare equal byte for byte.
    bytes: [max_name_length]u8 = @splat(0),
    len: usize = 0,

    /// Builds a name from `text`; fails when it is longer than the capacity.
    pub fn of(text: []const u8) error{NameTooLong}!Name {
        if (text.len > max_name_length) return error.NameTooLong;
        var name = Name{};
        @memcpy(name.bytes[0..text.len], text);
        name.len = text.len;
        return name;
    }

    /// The text of the name.
    pub fn slice(self: *const Name) []const u8 {
        return self.bytes[0..self.len];
    }
};

/// Longest file path a config value may hold, in bytes.
pub const max_path_length = 256;

/// Like `Name`, for a file path.
pub const Path = struct {
    bytes: [max_path_length]u8 = @splat(0),
    len: usize = 0,

    /// Builds a path from `text`; fails when it is longer than the capacity.
    pub fn of(text: []const u8) error{PathTooLong}!Path {
        if (text.len > max_path_length) return error.PathTooLong;
        var path = Path{};
        @memcpy(path.bytes[0..text.len], text);
        path.len = text.len;
        return path;
    }

    /// The text of the path; empty when none was set.
    pub fn slice(self: *const Path) []const u8 {
        return self.bytes[0..self.len];
    }
};

/// A feature with only an on/off switch. The default is chosen per feature.
pub const Switch = struct { enabled: bool = false };

test "a name keeps its text and refuses more than its capacity" {
    const name = try Name.of("home");
    try std.testing.expectEqualStrings("home", name.slice());
    try std.testing.expectEqual(@as(usize, 0), (Name{}).slice().len);
    const too_long: [max_name_length + 1]u8 = @splat('x');
    try std.testing.expectError(error.NameTooLong, Name.of(&too_long));
    try std.testing.expectEqualDeep(try Name.of("a"), try Name.of("a"));
}
