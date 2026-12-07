// SPDX-License-Identifier: GPL-3.0-or-later
//! Talks to Mango over its unix socket: long-lived `watch` connections that
//! feed a `MangoState`, and one-shot requests such as switching the tag.

const std = @import("std");
const net = std.Io.net;
const posix = std.posix;
const timed_read = @import("../ipc/timed_read.zig");
const fake_mango = @import("fake_mango.zig");
const LineSplitter = @import("line_splitter.zig").LineSplitter;
const MangoState = @import("mango_state.zig").MangoState;
const Change = @import("mango_state.zig").Change;
const ClientList = @import("mango_clients.zig").ClientList;

/// How long a one-shot request waits for Mango's reply.
pub const request_timeout_ms = 2000;
/// Longest reply line `request` accepts; sized for `get all-clients` with
/// many windows (about 700 bytes each).
pub const max_reply_length = 256 * 1024;
/// Bytes taken from the socket per read.
const read_chunk_length = 4096;
/// Longest `dispatch <command>` line `dispatch` builds.
const max_dispatch_line = 64;
const newline = '\n';

/// What `readLines` found.
pub const ReadResult = enum {
    /// Lines were read and none changed the state.
    unchanged,
    /// At least one line changed the state.
    changed,
    /// Mango closed the connection; stop watching.
    closed,
};

/// An open `watch` connection. Close it with `close`.
pub const WatchConnection = struct {
    stream: net.Stream,
    splitter: LineSplitter = .{},
    /// Overlong lines dropped since the last `readLines`; the caller logs it.
    dropped_lines: usize = 0,

    /// The descriptor to poll for readability.
    pub fn fd(connection: *const WatchConnection) posix.fd_t {
        return connection.stream.socket.handle;
    }

    /// Closes the socket.
    pub fn close(connection: *WatchConnection, io: std.Io) void {
        connection.stream.close(io);
    }

    /// Reads what is waiting (never blocks) and applies each complete line to
    /// `state`. `allocator` is only scratch space for the JSON parser.
    pub fn readLines(
        connection: *WatchConnection,
        io: std.Io,
        allocator: std.mem.Allocator,
        state: *MangoState,
    ) !ReadResult {
        var changed = false;
        while (try hasData(connection)) {
            var chunk: [read_chunk_length]u8 = undefined;
            var parts = [_][]u8{&chunk};
            const count = try connection.stream.read(io, &parts);
            if (count == 0) return .closed;
            if (try applyBytes(connection, allocator, state, chunk[0..count])) changed = true;
        }
        return if (changed) .changed else .unchanged;
    }
};

/// Connects to Mango's socket at `path`, asks to `watch <what>` and returns
/// the connection. Mango answers with the current state first.
pub fn connectWatch(io: std.Io, path: []const u8, what: []const u8) !WatchConnection {
    const stream = try connectTo(io, path);
    errdefer stream.close(io);
    var line_buffer: [64]u8 = undefined;
    const line = try std.fmt.bufPrint(&line_buffer, "watch {s}\n", .{what});
    try sendAll(io, stream, line);
    return .{ .stream = stream };
}

/// Sends one request line (without the newline) and returns Mango's one-line
/// reply, also without the newline. The caller frees it with `allocator`.
pub fn request(io: std.Io, allocator: std.mem.Allocator, path: []const u8, line: []const u8) ![]u8 {
    const stream = try connectTo(io, path);
    defer stream.close(io);
    try sendAll(io, stream, line);
    try sendAll(io, stream, "\n");
    return readReplyLine(io, allocator, stream);
}

/// Shows tag `tag_number` (1-based) on the focused monitor. Fails with
/// `error.TagSwitchRefused` unless Mango answers `"success":true`.
pub fn viewTag(io: std.Io, allocator: std.mem.Allocator, path: []const u8, tag_number: u8) !void {
    var line_buffer: [32]u8 = undefined;
    const line = try std.fmt.bufPrint(&line_buffer, "dispatch view,{d}", .{tag_number});
    const reply = try request(io, allocator, path, line);
    defer allocator.free(reply);
    if (std.mem.indexOf(u8, reply, "\"success\":true") == null) return error.TagSwitchRefused;
}

/// Runs the Mango command `command` (such as `quit`) like `mmsg -d` does:
/// sends `dispatch <command>`. Fails with `error.DispatchRefused` unless
/// Mango answers `"success":true`.
pub fn dispatch(io: std.Io, allocator: std.mem.Allocator, path: []const u8, command: []const u8) !void {
    var line_buffer: [max_dispatch_line]u8 = undefined;
    const line = try std.fmt.bufPrint(&line_buffer, "dispatch {s}", .{command});
    const reply = try request(io, allocator, path, line);
    defer allocator.free(reply);
    if (std.mem.indexOf(u8, reply, "\"success\":true") == null) return error.DispatchRefused;
}

/// Fills `list` with every window Mango knows (`get all-clients`).
/// `allocator` is scratch for the reply. Fails with `error.NotAClientList`
/// when Mango answers something else, such as an error object.
pub fn getClients(io: std.Io, allocator: std.mem.Allocator, path: []const u8, list: *ClientList) !void {
    const reply = try request(io, allocator, path, "get all-clients");
    defer allocator.free(reply);
    if (try list.applyLine(allocator, reply) == .ignored) return error.NotAClientList;
}

/// Focuses the window with Mango id `client_id`
/// (`dispatch client,<id>,focusid`). Fails with `error.DispatchRefused`
/// when Mango does not know the window.
pub fn focusClient(io: std.Io, allocator: std.mem.Allocator, path: []const u8, client_id: u32) !void {
    var command_buffer: [max_dispatch_line]u8 = undefined;
    const command = try std.fmt.bufPrint(&command_buffer, "client,{d},focusid", .{client_id});
    return dispatch(io, allocator, path, command);
}

fn connectTo(io: std.Io, path: []const u8) !net.Stream {
    const address = try net.UnixAddress.init(path);
    return address.connect(io);
}

fn sendAll(io: std.Io, stream: net.Stream, bytes: []const u8) !void {
    var writer = stream.writer(io, &.{});
    try writer.interface.writeAll(bytes);
}

// Zero-wait poll: true when a read would not block (data or end of stream).
fn hasData(connection: *const WatchConnection) !bool {
    var poll_fds = [_]posix.pollfd{
        .{ .fd = connection.fd(), .events = posix.POLL.IN, .revents = 0 },
    };
    return try posix.poll(&poll_fds, 0) > 0;
}

// Feeds `bytes` through the splitter and applies every line. Returns whether
// the state changed. The splitter may take only part of the bytes at a time.
fn applyBytes(
    connection: *WatchConnection,
    allocator: std.mem.Allocator,
    state: *MangoState,
    bytes: []const u8,
) !bool {
    var changed = false;
    var rest = bytes;
    while (rest.len > 0) {
        const taken = connection.splitter.feed(rest);
        rest = rest[taken..];
        while (connection.splitter.nextLine()) |line| {
            if (try state.applyLine(allocator, line) == .changed) changed = true;
        }
    }
    connection.dropped_lines += connection.splitter.takeDroppedCount();
    return changed;
}

fn readReplyLine(io: std.Io, allocator: std.mem.Allocator, stream: net.Stream) ![]u8 {
    const deadline = timed_read.deadlineAfter(io, request_timeout_ms);
    var reply: std.ArrayList(u8) = .empty;
    defer reply.deinit(allocator);
    while (reply.items.len < max_reply_length) {
        var chunk: [read_chunk_length]u8 = undefined;
        const count = try timed_read.readBefore(io, stream, &chunk, deadline);
        try reply.appendSlice(allocator, chunk[0..count]);
        if (std.mem.indexOfScalar(u8, reply.items, newline)) |end| {
            return allocator.dupe(u8, reply.items[0..end]);
        }
        // Closed without a newline: take what came.
        if (count == 0) return reply.toOwnedSlice(allocator);
    }
    return error.ReplyTooLong;
}

const monitors_line =
    \\{"monitors":[{"name":"DP-1","active":true,"layout_symbol":"T","active_client":{"id":1,"title":"term","appid":"foot"}}]}
;
const tags_line =
    \\{"all_tags":[{"monitor":"DP-1","tags":[{"index":2,"is_active":true,"is_urgent":false,"client_count":1}]}]}
;

test "a watch gets the initial state and a later change" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(io);
    defer fake.deinit(io);

    var connection = try connectWatch(io, fake.path(), "all-monitors");
    defer connection.close(io);
    var peer = try fake.acceptOne(io);
    defer peer.close(io);
    try std.testing.expectEqualStrings("watch all-monitors\n", try peer.readRequest(io));

    var state: MangoState = .{};
    try peer.send(io, monitors_line ++ "\n");
    try std.testing.expectEqual(ReadResult.changed, try readWhenReady(io, &connection, allocator, &state));
    try std.testing.expectEqualStrings("DP-1", state.focusedMonitor().?.name.slice());

    try peer.send(io, tags_line ++ "\n");
    try std.testing.expectEqual(ReadResult.changed, try readWhenReady(io, &connection, allocator, &state));
    try std.testing.expect(state.focusedMonitor().?.tags[1].active);
}

test "a line split over two reads is still applied" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(io);
    defer fake.deinit(io);
    var connection = try connectWatch(io, fake.path(), "all-monitors");
    defer connection.close(io);
    var peer = try fake.acceptOne(io);
    defer peer.close(io);
    _ = try peer.readRequest(io);

    var state: MangoState = .{};
    const half = monitors_line.len / 2;
    try peer.send(io, monitors_line[0..half]);
    try std.testing.expectEqual(ReadResult.unchanged, try readWhenReady(io, &connection, allocator, &state));
    try peer.send(io, monitors_line[half..] ++ "\n");
    try std.testing.expectEqual(ReadResult.changed, try readWhenReady(io, &connection, allocator, &state));
}

test "the server closing gives closed" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(io);
    defer fake.deinit(io);
    var connection = try connectWatch(io, fake.path(), "all-tags");
    defer connection.close(io);
    var peer = try fake.acceptOne(io);
    _ = try peer.readRequest(io);
    peer.close(io);

    var state: MangoState = .{};
    try std.testing.expectEqual(ReadResult.closed, try readWhenReady(io, &connection, allocator, &state));
}

// Waits (bounded) for the socket to become readable, then reads once.
fn readWhenReady(
    io: std.Io,
    connection: *WatchConnection,
    allocator: std.mem.Allocator,
    state: *MangoState,
) !ReadResult {
    var poll_fds = [_]posix.pollfd{
        .{ .fd = connection.fd(), .events = posix.POLL.IN, .revents = 0 },
    };
    if (try posix.poll(&poll_fds, request_timeout_ms) == 0) return error.Timeout;
    return connection.readLines(io, allocator, state);
}

test "viewTag sends dispatch view,3 and accepts success" {
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(std.testing.io);
    defer fake.deinit(std.testing.io);
    const thread = try fake.serveOneReply(std.testing.io, "{\"success\":true}\n");
    defer thread.join();

    try viewTag(std.testing.io, std.testing.allocator, fake.path(), 3);
    try std.testing.expectEqualStrings("dispatch view,3\n", fake.recordedRequest());
}

test "viewTag fails when Mango answers with an error" {
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(std.testing.io);
    defer fake.deinit(std.testing.io);
    const thread = try fake.serveOneReply(std.testing.io, "{\"error\":\"unknown function\"}\n");
    defer thread.join();

    const result = viewTag(std.testing.io, std.testing.allocator, fake.path(), 3);
    try std.testing.expectError(error.TagSwitchRefused, result);
}

test "dispatch sends the command and fails when Mango refuses" {
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(std.testing.io);
    defer fake.deinit(std.testing.io);
    const thread = try fake.serveOneReply(std.testing.io, "{\"success\":true}\n");
    try dispatch(std.testing.io, std.testing.allocator, fake.path(), "quit");
    thread.join();
    try std.testing.expectEqualStrings("dispatch quit\n", fake.recordedRequest());

    const refusing = try fake.serveOneReply(std.testing.io, "{\"error\":\"no\"}\n");
    defer refusing.join();
    const result = dispatch(std.testing.io, std.testing.allocator, fake.path(), "quit");
    try std.testing.expectError(error.DispatchRefused, result);
}

test "getClients asks for all-clients and parses the reply" {
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(std.testing.io);
    defer fake.deinit(std.testing.io);
    const thread = try fake.serveOneReply(std.testing.io, "{\"clients\":[{\"id\":7,\"title\":\"term\",\"tags\":[2]}]}\n");
    defer thread.join();

    var list = ClientList{};
    try getClients(std.testing.io, std.testing.allocator, fake.path(), &list);
    try std.testing.expectEqualStrings("get all-clients\n", fake.recordedRequest());
    try std.testing.expectEqual(1, list.count);
    try std.testing.expect(list.slice()[0].isOnTag(2));
}

test "getClients fails on an error reply" {
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(std.testing.io);
    defer fake.deinit(std.testing.io);
    const thread = try fake.serveOneReply(std.testing.io, "{\"error\":\"unknown command\"}\n");
    defer thread.join();

    var list = ClientList{};
    const result = getClients(std.testing.io, std.testing.allocator, fake.path(), &list);
    try std.testing.expectError(error.NotAClientList, result);
}

test "focusClient dispatches focusid for the client" {
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(std.testing.io);
    defer fake.deinit(std.testing.io);
    const thread = try fake.serveOneReply(std.testing.io, "{\"success\":true}\n");
    defer thread.join();

    try focusClient(std.testing.io, std.testing.allocator, fake.path(), 12);
    try std.testing.expectEqualStrings("dispatch client,12,focusid\n", fake.recordedRequest());
}

test "connecting to a missing path is an error" {
    const result = connectWatch(std.testing.io, ".zig-cache/tmp/no-mango.sock", "all-tags");
    try std.testing.expect(std.meta.isError(result));
}
