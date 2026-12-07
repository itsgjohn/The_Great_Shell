// SPDX-License-Identifier: GPL-3.0-or-later
//! A stand-in for Mango's socket, for tests only. It listens in a temporary
//! directory; a test accepts a connection and plays Mango's side by hand.

const std = @import("std");
const net = std.Io.net;
const timed_read = @import("../ipc/timed_read.zig");

const newline = '\n';
const max_request_length = 256;

/// A listening socket in a temporary directory.
pub const FakeMango = struct {
    tmp: std.testing.TmpDir,
    path_buffer: [net.UnixAddress.max_len]u8,
    path_length: usize,
    listener: net.Server,
    /// The request line the last `serveOneReply` thread received.
    request_buffer: [max_request_length]u8,
    request_length: usize,

    /// Fills `fake` in place, because it points into its own buffers.
    pub fn init(fake: *FakeMango, io: std.Io) !void {
        fake.tmp = std.testing.tmpDir(.{});
        errdefer fake.tmp.cleanup();
        // Relative, to stay within the short limit on socket paths.
        const socket_path = try std.fmt.bufPrint(&fake.path_buffer, ".zig-cache/tmp/{s}/mango.sock", .{fake.tmp.sub_path});
        fake.path_length = socket_path.len;
        const address = try net.UnixAddress.init(socket_path);
        fake.listener = try address.listen(io, .{});
        fake.request_length = 0;
    }

    /// Stops listening and removes the temporary directory.
    pub fn deinit(fake: *FakeMango, io: std.Io) void {
        fake.listener.deinit(io);
        fake.tmp.cleanup();
    }

    /// The socket path to give to the code under test.
    pub fn path(fake: *const FakeMango) []const u8 {
        return fake.path_buffer[0..fake.path_length];
    }

    /// Accepts one waiting connection. A client that connected earlier waits
    /// in the backlog, so a test needs no thread for this.
    pub fn acceptOne(fake: *FakeMango, io: std.Io) !Peer {
        return .{ .stream = try fake.listener.accept(io) };
    }

    /// Starts a thread that accepts one connection, records its request line
    /// and answers with `reply` before closing. Join the thread before reading
    /// `recordedRequest`.
    pub fn serveOneReply(fake: *FakeMango, io: std.Io, reply: []const u8) !std.Thread {
        return std.Thread.spawn(.{}, serveOne, .{ fake, io, reply });
    }

    /// The request line (newline included) seen by `serveOneReply`.
    pub fn recordedRequest(fake: *const FakeMango) []const u8 {
        return fake.request_buffer[0..fake.request_length];
    }
};

/// One accepted connection, seen from Mango's side.
pub const Peer = struct {
    stream: net.Stream,
    request_buffer: [max_request_length]u8 = undefined,

    /// Reads the client's request line, newline included.
    pub fn readRequest(peer: *Peer, io: std.Io) ![]const u8 {
        return readLine(io, peer.stream, &peer.request_buffer);
    }

    /// Writes `bytes` as they are, so a test can send half a line.
    pub fn send(peer: *Peer, io: std.Io, bytes: []const u8) !void {
        var writer = peer.stream.writer(io, &.{});
        try writer.interface.writeAll(bytes);
    }

    /// Closes the connection.
    pub fn close(peer: *Peer, io: std.Io) void {
        peer.stream.close(io);
    }
};

fn readLine(io: std.Io, stream: net.Stream, buffer: []u8) ![]const u8 {
    const deadline = timed_read.deadlineAfter(io, timed_read.default_timeout_ms);
    var length: usize = 0;
    while (length < buffer.len) {
        const count = try timed_read.readBefore(io, stream, buffer[length..], deadline);
        if (count == 0) return error.IncompleteRequest;
        length += count;
        if (std.mem.indexOfScalar(u8, buffer[0..length], newline)) |end| return buffer[0 .. end + 1];
    }
    return error.RequestTooLong;
}

// Thread body. Errors only get logged: the test on the other side fails then.
fn serveOne(fake: *FakeMango, io: std.Io, reply: []const u8) void {
    var peer = fake.acceptOne(io) catch |err| {
        std.log.warn("fake mango: {s}", .{@errorName(err)});
        return;
    };
    defer peer.close(io);
    const line = peer.readRequest(io) catch |err| {
        std.log.warn("fake mango: {s}", .{@errorName(err)});
        return;
    };
    @memcpy(fake.request_buffer[0..line.len], line);
    fake.request_length = line.len;
    peer.send(io, reply) catch |err| {
        std.log.warn("fake mango: {s}", .{@errorName(err)});
    };
}
