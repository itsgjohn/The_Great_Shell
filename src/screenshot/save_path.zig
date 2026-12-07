// SPDX-License-Identifier: GPL-3.0-or-later
//! Where a screenshot is saved: the configured folder with `~` turned into
//! the home folder, and the file name pattern filled with the local time.

const std = @import("std");
const local_time = @import("../clock/local_time.zig");

/// Longest saved path, folder and file name together.
pub const max_path_length = 1024;
/// Longest file name a pattern may produce.
const max_file_name_length = 255;

/// The two parts of a save path, both inside the caller's buffers.
pub const SavePath = struct {
    /// The folder, made when missing.
    directory: []const u8,
    /// The whole path of the file.
    file: []const u8,
};

/// Builds the save path for the moment `epoch_seconds` from the configured
/// `directory` and file name `pattern`. `home` replaces a leading `~`.
/// The result points into the two buffers.
pub fn resolve(
    directory_buffer: *[max_path_length]u8,
    file_buffer: *[max_path_length]u8,
    directory: []const u8,
    pattern: []const u8,
    home: ?[]const u8,
    epoch_seconds: i64,
) !SavePath {
    const folder = try expandHome(directory_buffer, directory, home);
    var name_buffer: [max_file_name_length + 1]u8 = undefined;
    const name = try fileName(&name_buffer, pattern, epoch_seconds);
    const trimmed = std.mem.trimEnd(u8, folder, "/");
    const file = try std.fmt.bufPrint(file_buffer, "{s}/{s}", .{ trimmed, name });
    return .{ .directory = folder, .file = file };
}

/// Replaces a leading `~` (alone or before `/`) in `directory` with `home`.
/// Other paths are copied as they are.
pub fn expandHome(buffer: []u8, directory: []const u8, home: ?[]const u8) ![]const u8 {
    const starts_with_home = std.mem.eql(u8, directory, "~") or std.mem.startsWith(u8, directory, "~/");
    if (!starts_with_home) return std.fmt.bufPrint(buffer, "{s}", .{directory});
    const home_path = home orelse return error.NoHome;
    if (home_path.len == 0) return error.NoHome;
    return std.fmt.bufPrint(buffer, "{s}{s}", .{ std.mem.trimEnd(u8, home_path, "/"), directory[1..] });
}

/// Fills the `strftime` pattern with the local time at `epoch_seconds`.
/// A result with a `/` is refused, as it would leave the folder.
pub fn fileName(buffer: []u8, pattern: []const u8, epoch_seconds: i64) ![]const u8 {
    var pattern_buffer: [max_file_name_length + 1]u8 = undefined;
    if (pattern.len > max_file_name_length) return error.NameTooLong;
    @memcpy(pattern_buffer[0..pattern.len], pattern);
    pattern_buffer[pattern.len] = 0;
    const name = try local_time.formatPattern(epoch_seconds, buffer, pattern_buffer[0..pattern.len :0]);
    if (std.mem.indexOfScalar(u8, name, '/') != null) return error.NameHasSlash;
    return name;
}

test "a leading tilde becomes the home folder" {
    var buffer: [max_path_length]u8 = undefined;
    try std.testing.expectEqualStrings("/home/me/Pictures", try expandHome(&buffer, "~/Pictures", "/home/me/"));
    try std.testing.expectEqualStrings("/home/me", try expandHome(&buffer, "~", "/home/me"));
    try std.testing.expectEqualStrings("/srv/~shots", try expandHome(&buffer, "/srv/~shots", "/home/me"));
    try std.testing.expectEqualStrings("~other/x", try expandHome(&buffer, "~other/x", "/home/me"));
    try std.testing.expectError(error.NoHome, expandHome(&buffer, "~/x", null));
}

test "the file name pattern is filled with the time" {
    var buffer: [max_file_name_length + 1]u8 = undefined;
    const name = try fileName(&buffer, "ryoshot-%Y%m%d-%H%M%S.png", 1609556645);
    // The zone is the machine's, so only the shape is fixed.
    try std.testing.expectEqual(@as(usize, "ryoshot-20210102-030405.png".len), name.len);
    try std.testing.expect(std.mem.startsWith(u8, name, "ryoshot-202"));
    try std.testing.expectEqualStrings("plain.png", try fileName(&buffer, "plain.png", 0));
}

test "a whole save path joins folder and name" {
    var directory_buffer: [max_path_length]u8 = undefined;
    var file_buffer: [max_path_length]u8 = undefined;
    const path = try resolve(&directory_buffer, &file_buffer, "~/Shots/", "a.png", "/home/me", 0);
    try std.testing.expectEqualStrings("/home/me/Shots/", path.directory);
    try std.testing.expectEqualStrings("/home/me/Shots/a.png", path.file);
}
