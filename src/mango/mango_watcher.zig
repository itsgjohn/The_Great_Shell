// SPDX-License-Identifier: GPL-3.0-or-later
//! Follows Mango's state for the daemon: two `watch` connections (monitors and
//! tags) feeding one `MangoState`, read from the event loop. When Mango goes
//! away the watcher stops; there is no reconnect timer, a config reload opens
//! a new watcher instead.

const std = @import("std");
const posix = std.posix;
const mango_socket = @import("mango_socket.zig");
const WatchConnection = mango_socket.WatchConnection;
const mango_state = @import("mango_state.zig");
const MangoState = mango_state.MangoState;
const MonitorName = mango_state.MonitorName;
const Title = mango_state.Title;
const max_tags = mango_state.max_tags;
const fake_mango = @import("fake_mango.zig");

/// How many connections the watcher holds, and so how many descriptors
/// `pollFds` returns.
pub const connection_count = 2;
/// Stands in for a closed connection in `pollFds`; `poll` skips it.
pub const unused_fd: posix.fd_t = -1;

/// What each connection watches, in `pollFds` order.
const watch_topics = [connection_count][]const u8{ "all-monitors", "all-tags" };
/// Room for "1,2,...,9": one digit per tag and a comma between them.
const tag_list_capacity = 2 * max_tags;

/// What the info line reports. It is logged again only when this changes,
/// so title changes and tag occupancy do not flood the log.
const Summary = struct {
    monitor_count: usize = 0,
    focused: MonitorName = .{},
    active_tags: [max_tags]bool = @splat(false),
};

/// The open connections to Mango and the state they keep up to date.
pub const MangoWatcher = struct {
    /// Null once closed; both close together.
    connections: [connection_count]?WatchConnection,
    state: MangoState = .{},
    /// Which connections have sent their first state line. Nothing is logged
    /// before both have, so the first line already shows the active tags.
    received_first: [connection_count]bool = @splat(false),
    last_summary: ?Summary = null,
    last_title: Title = .{},

    /// Connects to Mango's socket at `path` and starts both watches. Close
    /// the result with `close`.
    pub fn open(io: std.Io, path: []const u8) !MangoWatcher {
        var monitors = try mango_socket.connectWatch(io, path, watch_topics[0]);
        errdefer monitors.close(io);
        const tags = try mango_socket.connectWatch(io, path, watch_topics[1]);
        return .{ .connections = .{ monitors, tags } };
    }

    /// Closes whatever connections are still open.
    pub fn close(self: *MangoWatcher, io: std.Io) void {
        for (&self.connections) |*slot| {
            if (slot.*) |*connection| connection.close(io);
            slot.* = null;
        }
    }

    /// False once Mango has closed a connection (or a read failed).
    pub fn isOpen(self: *const MangoWatcher) bool {
        return self.connections[0] != null;
    }

    /// The descriptors to poll, `unused_fd` for closed ones. Pass the
    /// position of a readable one to `handleReadable`.
    pub fn pollFds(self: *const MangoWatcher) [connection_count]posix.fd_t {
        var fds: [connection_count]posix.fd_t = @splat(unused_fd);
        for (self.connections, &fds) |slot, *fd| {
            if (slot) |connection| fd.* = connection.fd();
        }
        return fds;
    }

    /// Reads what connection `index` has waiting and logs what changed.
    /// Closes the watcher (and logs one warning) when Mango goes away.
    /// `allocator` is only scratch space for the JSON parser.
    pub fn handleReadable(self: *MangoWatcher, io: std.Io, allocator: std.mem.Allocator, index: usize) void {
        const connection = if (self.connections[index]) |*open_connection| open_connection else return;
        const result = connection.readLines(io, allocator, &self.state) catch |err| {
            std.log.warn("mango: connection closed ({s})", .{@errorName(err)});
            self.close(io);
            return;
        };
        reportDroppedLines(connection);
        if (result == .closed) {
            std.log.warn("mango: connection closed", .{});
            self.close(io);
            return;
        }
        self.received_first[index] = true;
        self.logChanges();
    }

    // Logs the summary when it changed, and the title at debug level.
    fn logChanges(self: *MangoWatcher) void {
        for (self.received_first) |received| {
            if (!received) return;
        }
        const summary = summarize(&self.state);
        if (self.last_summary == null or !std.meta.eql(self.last_summary.?, summary)) {
            logSummary(summary);
            self.last_summary = summary;
        }
        const title = if (self.state.focusedMonitor()) |monitor| monitor.title else Title{};
        if (!std.meta.eql(title, self.last_title)) {
            std.log.debug("mango: title \"{s}\"", .{title.slice()});
            self.last_title = title;
        }
    }
};

fn reportDroppedLines(connection: *WatchConnection) void {
    if (connection.dropped_lines == 0) return;
    std.log.warn("mango: dropped {d} overlong line(s)", .{connection.dropped_lines});
    connection.dropped_lines = 0;
}

fn summarize(state: *const MangoState) Summary {
    var summary = Summary{ .monitor_count = state.monitor_count };
    const focused = state.focusedMonitor() orelse return summary;
    summary.focused = focused.name;
    for (focused.tags, &summary.active_tags) |tag, *active| active.* = tag.active;
    return summary;
}

fn logSummary(summary: Summary) void {
    var tag_buffer: [tag_list_capacity]u8 = undefined;
    const focused = if (summary.focused.len == 0) "none" else summary.focused.slice();
    std.log.info("mango: {d} monitor(s), focused {s}, tags {s}", .{
        summary.monitor_count,
        focused,
        formatActiveTags(&tag_buffer, summary.active_tags),
    });
}

// Lists the active tag numbers as "1,3", or "none".
fn formatActiveTags(buffer: *[tag_list_capacity]u8, active_tags: [max_tags]bool) []const u8 {
    var length: usize = 0;
    for (active_tags, 1..) |active, number| {
        if (!active) continue;
        if (length > 0) {
            buffer[length] = ',';
            length += 1;
        }
        // Tag numbers are single digits, so the buffer always has room.
        length += (std.fmt.bufPrint(buffer[length..], "{d}", .{number}) catch unreachable).len;
    }
    if (length == 0) return "none";
    return buffer[0..length];
}

test "active tags are listed with commas, or as none" {
    var buffer: [tag_list_capacity]u8 = undefined;
    var active: [max_tags]bool = @splat(false);
    try std.testing.expectEqualStrings("none", formatActiveTags(&buffer, active));
    active[0] = true;
    active[2] = true;
    try std.testing.expectEqualStrings("1,3", formatActiveTags(&buffer, active));
    active = @splat(true);
    try std.testing.expectEqualStrings("1,2,3,4,5,6,7,8,9", formatActiveTags(&buffer, active));
}

const monitors_line =
    \\{"monitors":[{"name":"HEADLESS-1","active":true,"active_client":{"title":"term"}},{"name":"DP-2","active":false}]}
;
const tags_line =
    \\{"all_tags":[{"monitor":"HEADLESS-1","tags":[{"index":2,"is_active":true,"client_count":1}]}]}
;

// The fake side of both watches, accepted in the order `open` connects.
const Peers = struct {
    items: [connection_count]fake_mango.Peer,

    fn accept(fake: *fake_mango.FakeMango, io: std.Io) !Peers {
        var monitors = try fake.acceptOne(io);
        errdefer monitors.close(io);
        return .{ .items = .{ monitors, try fake.acceptOne(io) } };
    }

    fn close(peers: *Peers, io: std.Io) void {
        for (&peers.items) |*peer| peer.close(io);
    }
};

// Waits (bounded) until connection `index` is readable, then handles it.
fn handleWhenReady(watcher: *MangoWatcher, io: std.Io, index: usize) !void {
    var poll_fds = [_]posix.pollfd{
        .{ .fd = watcher.pollFds()[index], .events = posix.POLL.IN, .revents = 0 },
    };
    if (try posix.poll(&poll_fds, mango_socket.request_timeout_ms) == 0) return error.Timeout;
    watcher.handleReadable(io, std.testing.allocator, index);
}

test "the watcher asks for both watches and follows the state" {
    const io = std.testing.io;
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(io);
    defer fake.deinit(io);
    var watcher = try MangoWatcher.open(io, fake.path());
    defer watcher.close(io);
    var peers = try Peers.accept(&fake, io);
    defer peers.close(io);
    try std.testing.expectEqualStrings("watch all-monitors\n", try peers.items[0].readRequest(io));
    try std.testing.expectEqualStrings("watch all-tags\n", try peers.items[1].readRequest(io));

    try peers.items[0].send(io, monitors_line ++ "\n");
    try handleWhenReady(&watcher, io, 0);
    try std.testing.expect(watcher.last_summary == null);
    try peers.items[1].send(io, tags_line ++ "\n");
    try handleWhenReady(&watcher, io, 1);

    const summary = watcher.last_summary.?;
    try std.testing.expectEqual(@as(usize, 2), summary.monitor_count);
    try std.testing.expectEqualStrings("HEADLESS-1", summary.focused.slice());
    try std.testing.expect(summary.active_tags[1]);
    try std.testing.expectEqualStrings("term", watcher.last_title.slice());
}

test "Mango closing a connection stops the watcher" {
    // This test makes the code warn on purpose; hide the expected warning so
    // test output stays empty unless something is really wrong.
    const saved_log_level = std.testing.log_level;
    std.testing.log_level = .err;
    defer std.testing.log_level = saved_log_level;
    const io = std.testing.io;
    var fake: fake_mango.FakeMango = undefined;
    try fake.init(io);
    defer fake.deinit(io);
    var watcher = try MangoWatcher.open(io, fake.path());
    defer watcher.close(io);
    var peers = try Peers.accept(&fake, io);
    peers.close(io);

    try handleWhenReady(&watcher, io, 1);
    try std.testing.expect(!watcher.isOpen());
    const fds = watcher.pollFds();
    try std.testing.expectEqual(unused_fd, fds[0]);
    try std.testing.expectEqual(unused_fd, fds[1]);
}

test "opening fails when Mango is not there" {
    const result = MangoWatcher.open(std.testing.io, ".zig-cache/tmp/no-mango-watcher.sock");
    try std.testing.expect(std.meta.isError(result));
}
