// SPDX-License-Identifier: GPL-3.0-or-later
//! The client's end of the socket: send one command line to the running daemon
//! and collect its reply.

const std = @import("std");
const net = std.Io.net;
const protocol = @import("protocol.zig");
const timed_read = @import("timed_read.zig");
const Server = @import("server.zig").Server;

/// What the daemon answered. Holds its own bytes, so nothing needs freeing.
pub const Reply = struct {
    buffer: [protocol.max_reply_length]u8 = undefined,
    length: usize = 0,

    /// The reply as received, newline included.
    pub fn text(reply: *const Reply) []const u8 {
        return reply.buffer[0..reply.length];
    }
};

/// Sends `line`, which must end in a newline, to the daemon at `socket_path`
/// and returns everything it answers before closing. Fails with
/// `error.DaemonNotReachable` if nothing accepts the connection.
pub fn sendCommand(io: std.Io, socket_path: []const u8, line: []const u8) !Reply {
    const address = try net.UnixAddress.init(socket_path);
    const stream = address.connect(io) catch return error.DaemonNotReachable;
    defer stream.close(io);

    // No buffer needed: the line is already whole.
    var writer = stream.writer(io, &.{});
    try writer.interface.writeAll(line);
    return readReply(io, stream);
}

// Reads until the daemon closes the connection.
fn readReply(io: std.Io, stream: net.Stream) !Reply {
    const deadline = timed_read.deadlineAfter(io, timed_read.default_timeout_ms);
    var reply: Reply = .{};
    while (reply.length < reply.buffer.len) {
        const count = try timed_read.readBefore(io, stream, reply.buffer[reply.length..], deadline);
        if (count == 0) return reply;
        reply.length += count;
    }
    return error.ReplyTooLong;
}

// Runs on a second thread, because `sendCommand` waits for the answer.
fn serveOne(server: *Server) void {
    var request = server.receive(std.testing.io) catch |err| {
        // The client side of the test then fails and reports it.
        std.log.warn("test server: {s}", .{@errorName(err)});
        return;
    };
    request.finish(std.testing.io) catch |err| {
        std.log.warn("test server: {s}", .{@errorName(err)});
    };
}

test "a command gets the daemon's reply" {
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var socket_buffer: [net.UnixAddress.max_len]u8 = undefined;
    const socket_path = try std.fmt.bufPrint(&socket_buffer, ".zig-cache/tmp/{s}/test.sock", .{tmp.sub_path});
    var lock_buffer: [net.UnixAddress.max_len]u8 = undefined;
    const lock_path = try std.fmt.bufPrint(&lock_buffer, "{s}.lock", .{socket_path});
    var server = try Server.open(io, socket_path, lock_path);
    defer server.close(io);

    const thread = try std.Thread.spawn(.{}, serveOne, .{&server});
    defer thread.join();

    const reply = try sendCommand(io, socket_path, "bogus\n");
    try std.testing.expectEqualStrings("err unknown command: bogus\n", reply.text());
}

test "without a daemon the client says so" {
    const result = sendCommand(std.testing.io, ".zig-cache/tmp/no-daemon.sock", "ping\n");
    try std.testing.expectError(error.DaemonNotReachable, result);
}
