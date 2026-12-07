// SPDX-License-Identifier: GPL-3.0-or-later
//! Reads one selection from its owner through a pipe, a piece at a time as
//! the loop finds data waiting, with a size cap and a deadline, so a large
//! or stuck owner can never block the shell.

const std = @import("std");
const linux = std.os.linux;
const mime = @import("mime.zig");
const setNonBlocking = @import("nonblocking.zig").setNonBlocking;

/// How long an owner may take to send its data.
pub const receive_timeout_ms = 5000;

/// Bytes asked for per `read`; the pipe holds 64 KiB by default.
const read_chunk_bytes = 64 * 1024;

const read_end = 0;
const write_end = 1;

/// How far a receive got.
pub const Progress = union(enum) {
    /// Still waiting for more data.
    more,
    /// The owner closed the pipe; the data (owned by the caller) is whole.
    done: []u8,
    /// The data is dropped.
    failed: mime.SkipReason,
};

/// One selection being read.
pub const Receiver = struct {
    /// The pipe's read end, non-blocking; polled by the loop.
    fd: linux.fd_t,
    kind: mime.Kind,
    bytes: std.ArrayList(u8) = .empty,
    max_bytes: usize,
    deadline_ms: i64,

    /// Opens the pipe. The caller hands `write_fd` to the owner (through
    /// `receive`) and closes it right after. Free the receiver with `deinit`.
    pub fn start(kind: mime.Kind, max_bytes: usize, now_ms: i64, write_fd: *linux.fd_t) !Receiver {
        var fds: [2]linux.fd_t = undefined;
        // Only our end is non-blocking: the write end is the owner's and
        // shares its flags with our copy.
        if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return error.PipeFailed;
        errdefer {
            _ = linux.close(fds[read_end]);
            _ = linux.close(fds[write_end]);
        }
        try setNonBlocking(fds[read_end]);
        write_fd.* = fds[write_end];
        return .{ .fd = fds[read_end], .kind = kind, .max_bytes = max_bytes, .deadline_ms = now_ms + receive_timeout_ms };
    }

    /// Closes the pipe and frees what was read so far.
    pub fn deinit(self: *Receiver, allocator: std.mem.Allocator) void {
        _ = linux.close(self.fd);
        self.bytes.deinit(allocator);
    }

    /// Milliseconds the loop may wait before `isOverdue` turns true.
    pub fn timeoutMs(self: *const Receiver, now_ms: i64) i32 {
        const left = @max(self.deadline_ms - now_ms, 0);
        return @intCast(@min(left, receive_timeout_ms));
    }

    /// True once the owner had its time.
    pub fn isOverdue(self: *const Receiver, now_ms: i64) bool {
        return now_ms >= self.deadline_ms;
    }

    /// Reads what is waiting in the pipe.
    pub fn readAvailable(self: *Receiver, allocator: std.mem.Allocator) Progress {
        while (true) {
            const spare = self.bytes.addManyAsSlice(allocator, read_chunk_bytes) catch return .{ .failed = .unreadable };
            const result = linux.read(self.fd, spare.ptr, spare.len);
            const errno = linux.errno(result);
            const count: usize = if (errno == .SUCCESS) result else 0;
            self.bytes.shrinkRetainingCapacity(self.bytes.items.len - spare.len + count);
            switch (errno) {
                .SUCCESS => {},
                .INTR => continue,
                .AGAIN => return .more,
                else => return .{ .failed = .unreadable },
            }
            if (self.bytes.items.len > self.max_bytes) return .{ .failed = .too_large };
            if (count == 0) return self.finish(allocator);
        }
    }

    fn finish(self: *Receiver, allocator: std.mem.Allocator) Progress {
        if (self.bytes.items.len == 0) return .{ .failed = .unreadable };
        const owned = self.bytes.toOwnedSlice(allocator) catch return .{ .failed = .unreadable };
        return .{ .done = owned };
    }
};

const testing = std.testing;

fn writeAndClose(fd: linux.fd_t, bytes: []const u8) !void {
    try testing.expectEqual(bytes.len, linux.write(fd, bytes.ptr, bytes.len));
    _ = linux.close(fd);
}

test "a short selection is read whole" {
    var write_fd: linux.fd_t = undefined;
    var receiver = try Receiver.start(.text, 100, 0, &write_fd);
    defer receiver.deinit(testing.allocator);
    try testing.expectEqual(Progress.more, receiver.readAvailable(testing.allocator));
    try writeAndClose(write_fd, "hello");
    const progress = receiver.readAvailable(testing.allocator);
    defer testing.allocator.free(progress.done);
    try testing.expectEqualStrings("hello", progress.done);
}

test "data over the cap is refused" {
    var write_fd: linux.fd_t = undefined;
    var receiver = try Receiver.start(.text, 4, 0, &write_fd);
    defer receiver.deinit(testing.allocator);
    try writeAndClose(write_fd, "hello");
    try testing.expectEqual(Progress{ .failed = .too_large }, receiver.readAvailable(testing.allocator));
}

test "an empty selection is unreadable" {
    var write_fd: linux.fd_t = undefined;
    var receiver = try Receiver.start(.text, 4, 0, &write_fd);
    defer receiver.deinit(testing.allocator);
    _ = linux.close(write_fd);
    try testing.expectEqual(Progress{ .failed = .unreadable }, receiver.readAvailable(testing.allocator));
}

test "the deadline counts down" {
    var write_fd: linux.fd_t = undefined;
    var receiver = try Receiver.start(.image, 4, 1000, &write_fd);
    defer receiver.deinit(testing.allocator);
    _ = linux.close(write_fd);
    try testing.expectEqual(@as(i32, receive_timeout_ms), receiver.timeoutMs(1000));
    try testing.expect(!receiver.isOverdue(1000 + receive_timeout_ms - 1));
    try testing.expect(receiver.isOverdue(1000 + receive_timeout_ms));
    try testing.expectEqual(@as(i32, 0), receiver.timeoutMs(1000 + 2 * receive_timeout_ms));
}
