// SPDX-License-Identifier: GPL-3.0-or-later
//! Writes the shell's selection to a client that pasted it, a piece at a
//! time as the pipe has room, so a slow reader never blocks the shell.

const std = @import("std");
const linux = std.os.linux;
const setNonBlocking = @import("nonblocking.zig").setNonBlocking;

/// How a write went.
pub const Progress = enum {
    /// The pipe is full; wait until the loop sees it writable.
    more,
    /// Everything was written, or the reader went away.
    done,
};

/// One paste being served.
pub const Sender = struct {
    /// The reader's pipe, owned by the sender; polled by the loop for room.
    fd: linux.fd_t,
    /// A copy of the data, owned by the sender, so the history may change
    /// meanwhile.
    bytes: []u8,
    written: usize = 0,

    /// Takes ownership of `fd` and copies `data`. Free with `deinit`.
    pub fn start(allocator: std.mem.Allocator, fd: linux.fd_t, data: []const u8) !Sender {
        errdefer _ = linux.close(fd);
        try setNonBlocking(fd);
        const copy = try allocator.dupe(u8, data);
        return .{ .fd = fd, .bytes = copy };
    }

    /// Closes the pipe, which tells the reader the data is whole.
    pub fn deinit(self: *Sender, allocator: std.mem.Allocator) void {
        _ = linux.close(self.fd);
        allocator.free(self.bytes);
    }

    /// Writes as much as the pipe takes.
    pub fn writeAvailable(self: *Sender) Progress {
        while (self.written < self.bytes.len) {
            const rest = self.bytes[self.written..];
            const result = linux.write(self.fd, rest.ptr, rest.len);
            switch (linux.errno(result)) {
                .SUCCESS => self.written += result,
                .INTR => continue,
                .AGAIN => return .more,
                // The reader closed early (EPIPE; the shell's runtime ignores
                // SIGPIPE) or the fd broke: nothing more to do.
                else => return .done,
            }
        }
        return .done;
    }
};

const testing = std.testing;

test "the data arrives whole once the reader drains the pipe" {
    var fds: [2]linux.fd_t = undefined;
    try testing.expectEqual(@as(usize, 0), linux.pipe2(&fds, .{ .CLOEXEC = true }));
    defer _ = linux.close(fds[0]);
    var sender = try Sender.start(testing.allocator, fds[1], "hello");
    defer sender.deinit(testing.allocator);
    try testing.expectEqual(Progress.done, sender.writeAvailable());
    var buffer: [16]u8 = undefined;
    const count = linux.read(fds[0], &buffer, buffer.len);
    try testing.expectEqualStrings("hello", buffer[0..count]);
}

test "a full pipe waits for room" {
    var fds: [2]linux.fd_t = undefined;
    try testing.expectEqual(@as(usize, 0), linux.pipe2(&fds, .{ .CLOEXEC = true }));
    defer _ = linux.close(fds[0]);
    const big = try testing.allocator.alloc(u8, 1024 * 1024);
    defer testing.allocator.free(big);
    @memset(big, 'x');
    var sender = try Sender.start(testing.allocator, fds[1], big);
    defer sender.deinit(testing.allocator);
    try testing.expectEqual(Progress.more, sender.writeAvailable());
    try testing.expect(sender.written > 0 and sender.written < big.len);
}
