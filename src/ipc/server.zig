// SPDX-License-Identifier: GPL-3.0-or-later
//! The daemon's end of the socket. It makes sure only one daemon runs, then
//! answers one command per connection.

const std = @import("std");
const net = std.Io.net;
const protocol = @import("protocol.zig");
const timed_read = @import("timed_read.zig");

/// The listening socket and the lock that makes this the only daemon.
pub const Server = struct {
    listener: net.Server,
    /// Kept open because closing it releases the lock.
    lock_file: std.Io.File,
    /// Borrowed from the caller of `open`.
    socket_path: []const u8,
    /// How long a client may take to send its line. Tests shorten it.
    read_timeout_ms: i64 = timed_read.default_timeout_ms,

    /// Takes the lock, replaces any socket file left behind and starts
    /// listening. Fails with `error.AlreadyRunning` if another daemon holds the
    /// lock. `socket_path` must stay valid until `close`.
    pub fn open(io: std.Io, socket_path: []const u8, lock_path: []const u8) !Server {
        const lock_file = try takeLock(io, lock_path);
        errdefer lock_file.close(io);

        // Safe only under the lock: nobody else can be using the file.
        try deleteIfPresent(io, socket_path);
        const address = try net.UnixAddress.init(socket_path);
        return .{
            .listener = try address.listen(io, .{}),
            .lock_file = lock_file,
            .socket_path = socket_path,
        };
    }

    /// Removes the socket file, stops listening and releases the lock.
    pub fn close(server: *Server, io: std.Io) void {
        deleteIfPresent(io, server.socket_path) catch |err| {
            // Not fatal: the next daemon replaces a file left behind.
            std.log.warn("ipc: cannot remove the socket: {s}", .{@errorName(err)});
        };
        server.listener.deinit(io);
        // Last, so a new daemon cannot start while this socket still exists.
        // The lock file itself stays: deleting it would let two daemons lock
        // two different files of the same name.
        server.lock_file.close(io);
        server.* = undefined;
    }

    /// The descriptor that becomes readable when a client is waiting.
    pub fn fd(server: *const Server) std.posix.fd_t {
        return server.listener.socket.handle;
    }

    /// Accepts one connection and reads its command line. Blocks if no client
    /// is waiting. The caller must answer the request with `Request.finish` or
    /// `Request.respond`, which also closes the connection.
    pub fn receive(server: *Server, io: std.Io) !Request {
        const stream = try server.listener.accept(io);
        errdefer stream.close(io);

        var line_buffer: [protocol.max_line_length]u8 = undefined;
        const line = try readLine(io, stream, &line_buffer, server.read_timeout_ms);
        var request = Request{ .stream = stream, .command = protocol.parseCommand(line) };
        request.keepArgument(protocol.argumentOf(line));
        request.keepValue(protocol.valueOf(line));
        request.keepLine(line);
        // Worked out now, while the line is at hand, for commands that need no
        // action by the daemon before they are answered.
        const reply = try protocol.replyFor(&request.default_reply_buffer, line);
        request.default_reply_length = reply.len;
        return request;
    }
};

/// One client's command, waiting for an answer.
pub const Request = struct {
    stream: net.Stream,
    /// Null if the line named no command.
    command: ?protocol.Command,
    default_reply_buffer: [protocol.max_reply_length]u8 = undefined,
    default_reply_length: usize = 0,
    argument_buffer: [protocol.max_argument_length]u8 = undefined,
    argument_length: ?usize = null,
    value_buffer: [protocol.max_argument_length]u8 = undefined,
    value_length: ?usize = null,
    /// The whole command line, for words too long for `argument` and `value`.
    line_buffer: [protocol.max_line_length]u8 = undefined,
    line_length: usize = 0,

    /// The second word of the line, if the client sent one.
    pub fn argument(request: *const Request) ?[]const u8 {
        const length = request.argument_length orelse return null;
        return request.argument_buffer[0..length];
    }

    /// The third word of the line (`40` in `volume set 40`), if sent.
    pub fn value(request: *const Request) ?[]const u8 {
        const length = request.value_length orelse return null;
        return request.value_buffer[0..length];
    }

    /// Word number `index` of the line (0 is the command), uncut; null when
    /// the line has fewer words. File paths come through here.
    pub fn lineWord(request: *const Request, index: usize) ?[]const u8 {
        return protocol.wordAt(request.line_buffer[0..request.line_length], index);
    }

    /// The line from word number `index` to its end (trailing newline cut);
    /// null when the line has fewer words. Values with spaces come here.
    pub fn lineRest(request: *const Request, index: usize) ?[]const u8 {
        return protocol.restFrom(request.line_buffer[0..request.line_length], index);
    }

    fn keepLine(request: *Request, line: []const u8) void {
        const length = @min(line.len, request.line_buffer.len);
        @memcpy(request.line_buffer[0..length], line[0..length]);
        request.line_length = length;
    }

    fn keepValue(request: *Request, word: ?[]const u8) void {
        const text = word orelse return;
        const length = @min(text.len, request.value_buffer.len);
        @memcpy(request.value_buffer[0..length], text[0..length]);
        request.value_length = length;
    }

    fn keepArgument(request: *Request, word: ?[]const u8) void {
        const text = word orelse return;
        const length = @min(text.len, request.argument_buffer.len);
        @memcpy(request.argument_buffer[0..length], text[0..length]);
        request.argument_length = length;
    }

    /// Sends the usual reply (`ok`, or the error for an unknown command) and
    /// closes the connection.
    pub fn finish(request: *Request, io: std.Io) !void {
        try request.respond(io, request.default_reply_buffer[0..request.default_reply_length]);
    }

    /// Sends `reply`, a whole line ending in a newline, and closes the
    /// connection.
    pub fn respond(request: *Request, io: std.Io, reply: []const u8) !void {
        defer request.stream.close(io);
        try writeReply(io, request.stream, reply);
    }
};

// Returns the open lock file, which holds the lock until it is closed.
fn takeLock(io: std.Io, lock_path: []const u8) !std.Io.File {
    return std.Io.Dir.cwd().createFile(io, lock_path, .{
        .truncate = false,
        .lock = .exclusive,
        .lock_nonblocking = true,
    }) catch |err| switch (err) {
        error.WouldBlock => error.AlreadyRunning,
        else => err,
    };
}

fn deleteIfPresent(io: std.Io, path: []const u8) !void {
    std.Io.Dir.cwd().deleteFile(io, path) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
}

// Returns the first line the client sends, newline included, stored in `buffer`.
fn readLine(io: std.Io, stream: net.Stream, buffer: []u8, timeout_ms: i64) ![]const u8 {
    const deadline = timed_read.deadlineAfter(io, timeout_ms);
    var length: usize = 0;
    while (length < buffer.len) {
        const count = try timed_read.readBefore(io, stream, buffer[length..], deadline);
        if (count == 0) return error.IncompleteCommand;
        length += count;
        if (std.mem.findScalar(u8, buffer[0..length], '\n')) |newline| {
            return buffer[0 .. newline + 1];
        }
    }
    return error.CommandTooLong;
}

fn writeReply(io: std.Io, stream: net.Stream, reply: []const u8) !void {
    // No buffer needed: the reply is already whole.
    var writer = stream.writer(io, &.{});
    try writer.interface.writeAll(reply);
}

// A server in a fresh temporary directory, for the tests below.
const TestServer = struct {
    tmp: std.testing.TmpDir,
    socket_buffer: [net.UnixAddress.max_len]u8,
    lock_buffer: [net.UnixAddress.max_len]u8,
    socket_path: []const u8,
    lock_path: []const u8,

    // Filled in place, because the paths point into the struct's own buffers.
    fn init(test_server: *TestServer) !void {
        test_server.tmp = std.testing.tmpDir(.{});
        errdefer test_server.tmp.cleanup();
        // Relative, to stay within the short limit on socket paths.
        const dir = ".zig-cache/tmp/{s}/{s}";
        test_server.socket_path = try std.fmt.bufPrint(
            &test_server.socket_buffer,
            dir,
            .{ test_server.tmp.sub_path, "test.sock" },
        );
        test_server.lock_path = try std.fmt.bufPrint(
            &test_server.lock_buffer,
            dir,
            .{ test_server.tmp.sub_path, "test.sock.lock" },
        );
    }

    fn open(test_server: *const TestServer) !Server {
        return Server.open(std.testing.io, test_server.socket_path, test_server.lock_path);
    }

    fn connect(test_server: *const TestServer) !net.Stream {
        const address = try net.UnixAddress.init(test_server.socket_path);
        return address.connect(std.testing.io);
    }
};

// Sends `line`, lets the server handle it and checks both results.
fn expectExchange(line: []const u8, command: ?protocol.Command, reply: []const u8) !void {
    const io = std.testing.io;
    var test_server: TestServer = undefined;
    try test_server.init();
    defer test_server.tmp.cleanup();
    var server = try test_server.open();
    defer server.close(io);

    // A connection waits in the backlog until accepted, so one thread will do.
    const client = try test_server.connect();
    defer client.close(io);
    try writeReply(io, client, line);
    var request = try server.receive(io);
    try std.testing.expectEqual(command, request.command);
    try request.finish(io);

    var buffer: [protocol.max_reply_length]u8 = undefined;
    const deadline = timed_read.deadlineAfter(io, timed_read.default_timeout_ms);
    const count = try timed_read.readBefore(io, client, &buffer, deadline);
    try std.testing.expectEqualStrings(reply, buffer[0..count]);
}

test "ping is answered with ok" {
    try expectExchange("ping\n", .ping, "ok\n");
}

test "the argument of a command is kept" {
    const io = std.testing.io;
    var test_server: TestServer = undefined;
    try test_server.init();
    defer test_server.tmp.cleanup();
    var server = try test_server.open();
    defer server.close(io);
    const client = try test_server.connect();
    defer client.close(io);
    try writeReply(io, client, "dnd toggle\n");
    var request = try server.receive(io);
    defer request.stream.close(io);
    try std.testing.expectEqualStrings("toggle", request.argument().?);
}

test "quit is answered with ok and handed to the caller" {
    try expectExchange("quit\n", .quit, "ok\n");
}

test "reload can be answered with an error after the daemon acted" {
    const io = std.testing.io;
    var test_server: TestServer = undefined;
    try test_server.init();
    defer test_server.tmp.cleanup();
    var server = try test_server.open();
    defer server.close(io);

    const client = try test_server.connect();
    defer client.close(io);
    try writeReply(io, client, "reload\n");
    var request = try server.receive(io);
    try std.testing.expectEqual(protocol.Command.reload, request.command.?);
    var reply_buffer: [protocol.max_reply_length]u8 = undefined;
    try request.respond(io, try protocol.errorReply(&reply_buffer, "line 2: bad"));

    var buffer: [protocol.max_reply_length]u8 = undefined;
    const deadline = timed_read.deadlineAfter(io, timed_read.default_timeout_ms);
    const count = try timed_read.readBefore(io, client, &buffer, deadline);
    try std.testing.expectEqualStrings("err line 2: bad\n", buffer[0..count]);
}

test "an unknown command is answered with an error" {
    try expectExchange("bogus\n", null, "err unknown command: bogus\n");
}

test "a silent client times out" {
    const io = std.testing.io;
    var test_server: TestServer = undefined;
    try test_server.init();
    defer test_server.tmp.cleanup();
    var server = try test_server.open();
    defer server.close(io);
    server.read_timeout_ms = 10;

    const client = try test_server.connect();
    defer client.close(io);
    try std.testing.expectError(error.Timeout, server.receive(io));
}

test "a client that closes before the newline is refused" {
    const io = std.testing.io;
    var test_server: TestServer = undefined;
    try test_server.init();
    defer test_server.tmp.cleanup();
    var server = try test_server.open();
    defer server.close(io);

    const client = try test_server.connect();
    client.close(io);
    try std.testing.expectError(error.IncompleteCommand, server.receive(io));
}

test "a line that is too long is refused" {
    const io = std.testing.io;
    var test_server: TestServer = undefined;
    try test_server.init();
    defer test_server.tmp.cleanup();
    var server = try test_server.open();
    defer server.close(io);

    const client = try test_server.connect();
    defer client.close(io);
    const line: [protocol.max_line_length]u8 = @splat('x');
    try writeReply(io, client, &line);
    try std.testing.expectError(error.CommandTooLong, server.receive(io));
}

test "a second server on the same paths is refused" {
    var test_server: TestServer = undefined;
    try test_server.init();
    defer test_server.tmp.cleanup();
    var server = try test_server.open();
    defer server.close(std.testing.io);

    try std.testing.expectError(error.AlreadyRunning, test_server.open());
}

test "closing removes the socket file and releases the lock" {
    const io = std.testing.io;
    var test_server: TestServer = undefined;
    try test_server.init();
    defer test_server.tmp.cleanup();
    var server = try test_server.open();
    server.close(io);

    const cwd = std.Io.Dir.cwd();
    try std.testing.expectError(error.FileNotFound, cwd.access(io, test_server.socket_path, .{}));
    var next_server = try test_server.open();
    next_server.close(io);
}

test "a socket file left behind is replaced" {
    const io = std.testing.io;
    var test_server: TestServer = undefined;
    try test_server.init();
    defer test_server.tmp.cleanup();
    const stale = try std.Io.Dir.cwd().createFile(io, test_server.socket_path, .{});
    stale.close(io);

    var server = try test_server.open();
    defer server.close(io);
    const client = try test_server.connect();
    client.close(io);
}
