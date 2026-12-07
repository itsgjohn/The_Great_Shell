// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the generated palette file lives: `[theme] colors_file` if set,
//! else `$XDG_CACHE_HOME/ryoku/colors.json`, else
//! `$HOME/.cache/ryoku/colors.json`. Pure text work, no file access.

const std = @import("std");

const app_dir_name = "ryoku";
const file_name = "colors.json";
const home_cache_dir = ".cache";

/// What the path depends on besides the config.
pub const Environment = struct {
    xdg_cache_home: ?[]const u8 = null,
    home: ?[]const u8 = null,
};

/// Writes the palette file's path into `buffer`. `override` is the config's
/// `colors_file` (empty when unset). Returns null when no place can be found.
pub fn resolve(buffer: []u8, override: []const u8, environment: Environment) error{NoSpaceLeft}!?[]const u8 {
    if (override.len != 0) return try std.fmt.bufPrint(buffer, "{s}", .{override});
    if (nonEmpty(environment.xdg_cache_home)) |base| {
        return try std.fmt.bufPrint(buffer, "{s}/{s}/{s}", .{ base, app_dir_name, file_name });
    }
    if (nonEmpty(environment.home)) |home| {
        return try std.fmt.bufPrint(buffer, "{s}/{s}/{s}/{s}", .{ home, home_cache_dir, app_dir_name, file_name });
    }
    return null;
}

/// Splits a path into its directory and file name. A bare name has the
/// directory `.`.
pub fn split(path: []const u8) struct { directory: []const u8, name: []const u8 } {
    const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return .{ .directory = ".", .name = path };
    if (slash == 0) return .{ .directory = "/", .name = path[1..] };
    return .{ .directory = path[0..slash], .name = path[slash + 1 ..] };
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const text = value orelse return null;
    if (text.len == 0) return null;
    return text;
}

test "the config override wins" {
    var buffer: [128]u8 = undefined;
    const path = try resolve(&buffer, "/tmp/c.json", .{ .xdg_cache_home = "/xdg", .home = "/home/me" });
    try std.testing.expectEqualStrings("/tmp/c.json", path.?);
}

test "xdg cache home wins over home" {
    var buffer: [128]u8 = undefined;
    const path = try resolve(&buffer, "", .{ .xdg_cache_home = "/xdg", .home = "/home/me" });
    try std.testing.expectEqualStrings("/xdg/ryoku/colors.json", path.?);
}

test "home is the fallback and nothing set gives null" {
    var buffer: [128]u8 = undefined;
    const path = try resolve(&buffer, "", .{ .xdg_cache_home = "", .home = "/home/me" });
    try std.testing.expectEqualStrings("/home/me/.cache/ryoku/colors.json", path.?);
    try std.testing.expectEqual(@as(?[]const u8, null), try resolve(&buffer, "", .{}));
}

test "a buffer that is too small is an error" {
    var buffer: [4]u8 = undefined;
    try std.testing.expectError(error.NoSpaceLeft, resolve(&buffer, "/tmp/c.json", .{}));
}

test "a path splits into directory and name" {
    const nested = split("/a/b/colors.json");
    try std.testing.expectEqualStrings("/a/b", nested.directory);
    try std.testing.expectEqualStrings("colors.json", nested.name);
    try std.testing.expectEqualStrings(".", split("colors.json").directory);
    try std.testing.expectEqualStrings("/", split("/colors.json").directory);
    try std.testing.expectEqualStrings("colors.json", split("/colors.json").name);
}
