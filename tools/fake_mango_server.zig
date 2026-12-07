// SPDX-License-Identifier: GPL-3.0-or-later
//! `fake-mango`: a stand-in for Mango's IPC socket, for the headless checks.
//! Usage: fake-mango [--clients <clients.json>] <socket path> <monitors.json>
//!        <tags.json> [<after.json>]
//! It answers `watch all-monitors` and `watch all-tags` with the first line of
//! the matching file and keeps those connections open, like Mango does.
//! `get all-clients` gets the first line of the clients file (an empty list
//! without one), `get all-monitors` and `get all-tags` get the state lines,
//! and `dispatch ...` gets `{"success":true}`; these are closed.
//! Any other request gets an error object. Every request line it receives is
//! printed to stdout, so a check can tell what was asked and dispatched.
//! With an `after.json`, any `dispatch ...` request makes it send that
//! file's first line to every open tags watch, like Mango does when a tag
//! switch changes the tags.

const std = @import("std");
const net = std.Io.net;

/// Longest request line accepted; Mango's own requests are far shorter.
const max_request_length = 256;
/// Largest state file accepted.
const max_file_bytes = 64 * 1024;
/// Watch connections kept open at once; more than the shell ever makes.
const max_open_watches = 16;
const usage_status = 2;
const usage_text = "Usage: fake-mango [--clients <clients.json>] <socket path> <monitors.json> <tags.json> [<after.json>]\n";
const clients_option = "--clients";
const empty_clients_reply = "{\"clients\":[]}";
const success_reply = "{\"success\":true}";
const dispatch_prefix = "dispatch";
const tags_watch_request = "watch all-tags";
const unknown_reply = "{\"error\":\"unknown command\"}";

/// The state lines the fake answers watches with.
const Replies = struct {
    monitors: []const u8,
    tags: []const u8,
    /// The `get all-clients` reply.
    clients: []const u8 = empty_clients_reply,
    /// Sent to the tags watches after a dispatch; null for no change.
    after_dispatch: ?[]const u8 = null,
};

/// Listens and answers requests until killed.
pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    const arena = init.arena.allocator();
    const all_args = try init.minimal.args.toSlice(arena);
    var clients_path: ?[]const u8 = null;
    var args = all_args[1..];
    if (args.len >= 2 and std.mem.eql(u8, args[0], clients_option)) {
        clients_path = args[1];
        args = args[2..];
    }
    if (args.len != 3 and args.len != 4) {
        try std.Io.File.stderr().writeStreamingAll(io, usage_text);
        return usage_status;
    }
    var replies = Replies{
        .monitors = try readFirstLine(io, arena, args[1]),
        .tags = try readFirstLine(io, arena, args[2]),
        .after_dispatch = if (args.len == 4) try readFirstLine(io, arena, args[3]) else null,
    };
    if (clients_path) |path| replies.clients = try readFirstLine(io, arena, path);
    const address = try net.UnixAddress.init(args[0]);
    var listener = try address.listen(io, .{});
    defer listener.deinit(io);
    try serveForever(io, &listener, replies);
}

// A watch connection kept open, and whether it watches the tags.
const OpenWatch = struct { stream: net.Stream, is_tags: bool };

// Accepts one client at a time. Watch connections are kept in `open_watches`
// so they stay open until the process ends.
fn serveForever(io: std.Io, listener: *net.Server, replies: Replies) !noreturn {
    var open_watches: [max_open_watches]OpenWatch = undefined;
    var open_count: usize = 0;
    while (true) {
        const stream = try listener.accept(io);
        var buffer: [max_request_length]u8 = undefined;
        const line = readRequestLine(io, stream, &buffer) catch |err| {
            std.log.warn("fake mango: {s}", .{@errorName(err)});
            stream.close(io);
            continue;
        };
        const keep = answerClient(io, stream, line, replies) catch |err| blk: {
            std.log.warn("fake mango: {s}", .{@errorName(err)});
            break :blk false;
        };
        if (isDispatch(line)) pushAfterDispatch(io, open_watches[0..open_count], replies);
        if (keep and open_count < max_open_watches) {
            open_watches[open_count] = .{ .stream = stream, .is_tags = isTagsWatch(line) };
            open_count += 1;
        } else {
            stream.close(io);
        }
    }
}

// Records the request on stdout and replies. Returns whether the
// connection is a watch to keep open.
fn answerClient(io: std.Io, stream: net.Stream, line: []const u8, replies: Replies) !bool {
    try std.Io.File.stdout().writeStreamingAll(io, line);
    if (replyFor(line, replies)) |watch_reply| {
        try sendLine(io, stream, watch_reply);
        return true;
    }
    try sendLine(io, stream, oneShotReplyFor(line, replies));
    return false;
}

/// The reply to a one-shot request: the client list or a state line,
/// success for any dispatch, or an error object.
fn oneShotReplyFor(request_line: []const u8, replies: Replies) []const u8 {
    const request = std.mem.trimEnd(u8, request_line, "\r\n");
    if (std.mem.eql(u8, request, "get all-clients")) return replies.clients;
    if (std.mem.eql(u8, request, "get all-monitors")) return replies.monitors;
    if (std.mem.eql(u8, request, "get all-tags")) return replies.tags;
    if (isDispatch(request)) return success_reply;
    return unknown_reply;
}

fn isDispatch(request_line: []const u8) bool {
    return std.mem.startsWith(u8, request_line, dispatch_prefix);
}

fn isTagsWatch(request_line: []const u8) bool {
    return std.mem.eql(u8, std.mem.trimEnd(u8, request_line, "\r\n"), tags_watch_request);
}

// Sends the changed tags to every tags watch, if the fake was given them.
fn pushAfterDispatch(io: std.Io, watches: []const OpenWatch, replies: Replies) void {
    const after = replies.after_dispatch orelse return;
    for (watches) |watch| {
        if (!watch.is_tags) continue;
        sendLine(io, watch.stream, after) catch |err| std.log.warn("fake mango: {s}", .{@errorName(err)});
    }
}

/// The state line for a watch request, or null for anything else.
fn replyFor(request_line: []const u8, replies: Replies) ?[]const u8 {
    const request = std.mem.trimEnd(u8, request_line, "\r\n");
    if (std.mem.eql(u8, request, "watch all-monitors")) return replies.monitors;
    if (std.mem.eql(u8, request, "watch all-tags")) return replies.tags;
    return null;
}

// Reads up to and including the first newline; a client that closes first
// gives what it sent.
fn readRequestLine(io: std.Io, stream: net.Stream, buffer: []u8) ![]const u8 {
    var length: usize = 0;
    while (length < buffer.len) {
        var parts = [_][]u8{buffer[length..]};
        const count = try stream.read(io, &parts);
        if (count == 0) return buffer[0..length];
        length += count;
        if (std.mem.indexOfScalar(u8, buffer[0..length], '\n')) |end| return buffer[0 .. end + 1];
    }
    return error.RequestTooLong;
}

fn sendLine(io: std.Io, stream: net.Stream, line: []const u8) !void {
    var writer = stream.writer(io, &.{});
    try writer.interface.writeAll(line);
    try writer.interface.writeAll("\n");
}

// The file's first line without its newline; the arena frees it at exit.
fn readFirstLine(io: std.Io, arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(max_file_bytes));
    return firstLine(text);
}

fn firstLine(text: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
    return text[0..end];
}

test "watch requests get their state line, others get null" {
    const replies = Replies{ .monitors = "M", .tags = "T" };
    try std.testing.expectEqualStrings("M", replyFor("watch all-monitors\n", replies).?);
    try std.testing.expectEqualStrings("T", replyFor("watch all-tags\n", replies).?);
    try std.testing.expect(replyFor("dispatch view,3\n", replies) == null);
}

test "one-shot requests get the clients, success or an error" {
    const replies = Replies{ .monitors = "M", .tags = "T", .clients = "C" };
    try std.testing.expectEqualStrings("C", oneShotReplyFor("get all-clients\n", replies));
    try std.testing.expectEqualStrings("M", oneShotReplyFor("get all-monitors\n", replies));
    try std.testing.expectEqualStrings("T", oneShotReplyFor("get all-tags\n", replies));
    try std.testing.expectEqualStrings(success_reply, oneShotReplyFor("dispatch client,3,focusid\n", replies));
    try std.testing.expectEqualStrings(unknown_reply, oneShotReplyFor("get version\n", replies));
    const without_file = Replies{ .monitors = "M", .tags = "T" };
    try std.testing.expectEqualStrings(empty_clients_reply, oneShotReplyFor("get all-clients\n", without_file));
}

test "dispatch and tags watch requests are told apart" {
    try std.testing.expect(isDispatch("dispatch view,3\n"));
    try std.testing.expect(!isDispatch("watch all-tags\n"));
    try std.testing.expect(isTagsWatch("watch all-tags\n"));
    try std.testing.expect(!isTagsWatch("watch all-monitors\n"));
}

test "only the first line of a state file is sent" {
    try std.testing.expectEqualStrings("{\"a\":1}", firstLine("{\"a\":1}\n{\"b\":2}\n"));
    try std.testing.expectEqualStrings("{}", firstLine("{}"));
}
