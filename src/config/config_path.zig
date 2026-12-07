// SPDX-License-Identifier: GPL-3.0-or-later
//! Where `shell.conf` lives: `$XDG_CONFIG_HOME/ryoku/shell.conf`, else
//! `$HOME/.config/ryoku/shell.conf`. Pure text work, no file access.

const std = @import("std");

const file_name = "shell.conf";
const app_dir_name = "ryoku";
const home_config_dir = ".config";

/// The name of the config file inside its directory.
pub const config_file_name = file_name;

/// Writes the config directory into `buffer`. Returns null when neither
/// variable is usable (unset or empty), so the shell runs on defaults.
pub fn directoryPath(
    buffer: []u8,
    xdg_config_home: ?[]const u8,
    home: ?[]const u8,
) error{NoSpaceLeft}!?[]const u8 {
    if (nonEmpty(xdg_config_home)) |base| {
        return try std.fmt.bufPrint(buffer, "{s}/{s}", .{ base, app_dir_name });
    }
    if (nonEmpty(home)) |home_dir| {
        return try std.fmt.bufPrint(buffer, "{s}/{s}/{s}", .{ home_dir, home_config_dir, app_dir_name });
    }
    return null;
}

/// Writes the full path of `shell.conf` into `buffer`; null as above.
pub fn filePath(
    buffer: []u8,
    xdg_config_home: ?[]const u8,
    home: ?[]const u8,
) error{NoSpaceLeft}!?[]const u8 {
    const directory = try directoryPath(buffer, xdg_config_home, home) orelse return null;
    // The directory already sits at the start of `buffer`; append in place.
    const suffix = "/" ++ file_name;
    if (buffer.len < directory.len + suffix.len) return error.NoSpaceLeft;
    @memcpy(buffer[directory.len..][0..suffix.len], suffix);
    return buffer[0 .. directory.len + suffix.len];
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const text = value orelse return null;
    if (text.len == 0) return null;
    return text;
}

test "xdg config home wins over home" {
    var buffer: [128]u8 = undefined;
    const directory = try directoryPath(&buffer, "/xdg", "/home/me");
    try std.testing.expectEqualStrings("/xdg/ryoku", directory.?);
}

test "home is used when xdg config home is unset or empty" {
    var buffer: [128]u8 = undefined;
    const unset = try directoryPath(&buffer, null, "/home/me");
    try std.testing.expectEqualStrings("/home/me/.config/ryoku", unset.?);
    const empty = try directoryPath(&buffer, "", "/home/me");
    try std.testing.expectEqualStrings("/home/me/.config/ryoku", empty.?);
}

test "no variables means no path" {
    var buffer: [128]u8 = undefined;
    try std.testing.expectEqual(null, try directoryPath(&buffer, null, null));
    try std.testing.expectEqual(null, try filePath(&buffer, "", ""));
}

test "file path ends in shell.conf" {
    var buffer: [128]u8 = undefined;
    const path = try filePath(&buffer, "/xdg", null);
    try std.testing.expectEqualStrings("/xdg/ryoku/shell.conf", path.?);
}

test "a buffer that is too small is an error" {
    var buffer: [4]u8 = undefined;
    try std.testing.expectError(error.NoSpaceLeft, filePath(&buffer, "/xdg", null));
}
