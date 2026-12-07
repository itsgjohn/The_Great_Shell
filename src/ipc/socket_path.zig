// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the daemon's socket and its lock file live. The names match upstream
//! Ryoku, so both sides of a connection find each other.

const std = @import("std");

const socket_name = "ryoku-shell.sock";
const lock_suffix = ".lock";
/// Used when the session provides no runtime directory.
const fallback_dir = "/tmp";

/// Returns the socket path, stored in `buffer`. `runtime_dir` is the value of
/// `XDG_RUNTIME_DIR`, or null if it is not set.
pub fn socketPath(buffer: []u8, runtime_dir: ?[]const u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{s}/{s}", .{ chooseDir(runtime_dir), socket_name });
}

/// Returns the path of the lock file that goes with the socket, stored in
/// `buffer`. `runtime_dir` is as for `socketPath`.
pub fn lockPath(buffer: []u8, runtime_dir: ?[]const u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{s}/{s}{s}", .{
        chooseDir(runtime_dir),
        socket_name,
        lock_suffix,
    });
}

// An empty value counts as unset.
fn chooseDir(runtime_dir: ?[]const u8) []const u8 {
    const dir = runtime_dir orelse return fallback_dir;
    if (dir.len == 0) return fallback_dir;
    return dir;
}

test "the socket lives in the runtime directory" {
    var buffer: [128]u8 = undefined;
    const path = try socketPath(&buffer, "/run/user/1000");
    try std.testing.expectEqualStrings("/run/user/1000/ryoku-shell.sock", path);
}

test "without a runtime directory the socket lives in /tmp" {
    var buffer: [128]u8 = undefined;
    try std.testing.expectEqualStrings("/tmp/ryoku-shell.sock", try socketPath(&buffer, null));
    try std.testing.expectEqualStrings("/tmp/ryoku-shell.sock", try socketPath(&buffer, ""));
}

test "the lock file sits next to the socket" {
    var buffer: [128]u8 = undefined;
    const path = try lockPath(&buffer, "/run/user/1000");
    try std.testing.expectEqualStrings("/run/user/1000/ryoku-shell.sock.lock", path);
    try std.testing.expectEqualStrings("/tmp/ryoku-shell.sock.lock", try lockPath(&buffer, null));
}

test "a path that does not fit is an error" {
    var tiny_buffer: [8]u8 = undefined;
    try std.testing.expectError(error.NoSpaceLeft, socketPath(&tiny_buffer, null));
}
