// SPDX-License-Identifier: GPL-3.0-or-later
//! For tests only: writes a small shell script into a testing temp folder
//! and gives its absolute path, so tests can stand in a fake polkit helper
//! without touching the real one.

const std = @import("std");
const testing = std.testing;

/// Writes `text` as an executable file `name` in `tmp`. Returns its absolute
/// path, which the caller frees with `testing.allocator`.
pub fn write(tmp: *testing.TmpDir, name: []const u8, text: []const u8) ![]u8 {
    try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = text });
    try tmp.dir.setFilePermissions(testing.io, name, .executable_file, .{});
    return absolutePath(tmp, name);
}

/// The absolute path of `name` in `tmp` (which need not exist yet: the
/// folder is resolved). The caller frees it with `testing.allocator`.
pub fn absolutePath(tmp: *testing.TmpDir, name: []const u8) ![]u8 {
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const relative = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const folder = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, relative, testing.allocator);
    defer testing.allocator.free(folder);
    return std.fmt.allocPrint(testing.allocator, "{s}/{s}", .{ folder, name });
}
