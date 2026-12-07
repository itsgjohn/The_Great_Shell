// SPDX-License-Identifier: GPL-3.0-or-later
//! Puts an fd into non-blocking mode, so the clipboard's pipes never stall
//! the shell's loop when the other side is slow.

const std = @import("std");
const linux = std.os.linux;

/// Sets `O_NONBLOCK` on `fd`, keeping its other status flags.
pub fn setNonBlocking(fd: linux.fd_t) !void {
    const current = linux.fcntl(fd, linux.F.GETFL, 0);
    if (linux.errno(current) != .SUCCESS) return error.FcntlFailed;
    const nonblock_bit: u32 = @bitCast(linux.O{ .NONBLOCK = true });
    const updated = linux.fcntl(fd, linux.F.SETFL, current | nonblock_bit);
    if (linux.errno(updated) != .SUCCESS) return error.FcntlFailed;
}

test "a pipe end becomes non-blocking" {
    var fds: [2]linux.fd_t = undefined;
    try std.testing.expectEqual(@as(usize, 0), linux.pipe2(&fds, .{ .CLOEXEC = true }));
    defer _ = linux.close(fds[0]);
    defer _ = linux.close(fds[1]);
    try setNonBlocking(fds[0]);
    var byte: [1]u8 = undefined;
    try std.testing.expectEqual(linux.E.AGAIN, linux.errno(linux.read(fds[0], &byte, 1)));
}
