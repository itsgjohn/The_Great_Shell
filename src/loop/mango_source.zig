// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks Mango into the loop: one slot per watch connection, open only while
//! a bar shows tags or a title, the Mango state handed to the bars, and tag
//! switches sent back to Mango.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const mango_watcher = @import("../mango/mango_watcher.zig");
const MangoWatcher = mango_watcher.MangoWatcher;
const mango_socket = @import("../mango/mango_socket.zig");
const poll_slot = @import("poll_slot.zig");
const MangoState = @import("../mango/mango_state.zig").MangoState;
const RequestRouter = @import("request_router.zig").RequestRouter;

/// Mango as a loop source (see `sources.zig` for the shape).
pub const MangoSource = struct {
    /// Poll slots this source needs: one per watch connection.
    pub const slot_count = mango_watcher.connection_count;

    io: std.Io,
    /// Scratch space for the JSON parser and the tag-switch request.
    allocator: std.mem.Allocator,
    /// Mango's socket, null when Mango did not say.
    path: ?[]const u8,
    watcher: ?MangoWatcher = null,
    /// Set when a watch line arrived, until `leaveRequests` says so.
    state_changed: bool = false,

    /// A closed source; `sync` opens it when the config wants Mango.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, path: ?[]const u8) MangoSource {
        return .{ .io = io, .allocator = allocator, .path = path };
    }

    /// Opens or closes the watcher to match `config`. A watcher that Mango
    /// has closed counts as closed, so a reload is what tries again.
    pub fn sync(self: *MangoSource, config: *const schema.Config) void {
        const wanted = config.bar.needsMango();
        if (self.watcher) |*watcher| {
            if (wanted and watcher.isOpen()) return;
            watcher.close(self.io);
            self.watcher = null;
        }
        if (!wanted) return;
        const path = self.path orelse {
            std.log.warn("mango: MANGO_INSTANCE_SIGNATURE not set, tags and title stay empty", .{});
            return;
        };
        self.watcher = MangoWatcher.open(self.io, path) catch |err| {
            std.log.warn("mango: cannot connect to {s}: {s}", .{ path, @errorName(err) });
            return;
        };
    }

    /// Closes the watcher, if open.
    pub fn close(self: *MangoSource) void {
        if (self.watcher) |*watcher| watcher.close(self.io);
        self.watcher = null;
    }

    /// Points the slots at the open connections; Mango sets no timeout.
    pub fn setPollFds(self: *MangoSource, slots: *[slot_count]posix.pollfd) i32 {
        const fds = if (self.watcher) |watcher| watcher.pollFds() else @as([slot_count]posix.fd_t, @splat(poll_slot.unused_fd));
        for (fds, slots) |fd, *slot| slot.fd = fd;
        return poll_slot.wait_forever;
    }

    /// Hands each readable connection to the watcher; true when one was.
    pub fn process(self: *MangoSource, slots: *const [slot_count]posix.pollfd) bool {
        const watcher = if (self.watcher) |*open_watcher| open_watcher else return false;
        var any_read = false;
        for (slots, 0..) |slot, index| {
            if (slot.revents == 0) continue;
            watcher.handleReadable(self.io, self.allocator, index);
            any_read = true;
        }
        if (any_read) self.state_changed = true;
        return any_read;
    }

    /// Hands the bars the Mango state, or none when Mango is not followed.
    pub fn show(self: *const MangoSource, bars: *BarSet) void {
        const watcher = if (self.watcher) |*open_watcher| open_watcher else return bars.update(.{ .mango = null });
        bars.update(.{ .mango = &watcher.state });
    }

    /// Tells the others (an open overview) that the tags or windows changed.
    pub fn leaveRequests(self: *MangoSource, router: *RequestRouter) void {
        if (!self.state_changed) return;
        self.state_changed = false;
        _ = router.push(.windows_changed);
    }

    /// The followed Mango state, or null while Mango is not watched.
    pub fn watchedState(self: *const MangoSource) ?*const MangoState {
        const watcher = if (self.watcher) |*open_watcher| open_watcher else return null;
        return &watcher.state;
    }

    /// Asks Mango to show `tag_number`; a failure is logged and otherwise
    /// ignored, since the bar follows Mango's own report of the tags anyway.
    pub fn switchTag(self: *const MangoSource, tag_number: u8) void {
        const path = self.path orelse return;
        mango_socket.viewTag(self.io, self.allocator, path, tag_number) catch |err| {
            std.log.warn("mango: cannot switch to tag {d}: {s}", .{ tag_number, @errorName(err) });
        };
    }
};

test "without tags or a title Mango is not followed" {
    var source = MangoSource.init(std.testing.io, std.testing.allocator, "/nonexistent/mango");
    defer source.close();
    var config = schema.Config{};
    config.bar.left = .{};
    config.bar.center = .{};
    var slots: [MangoSource.slot_count]posix.pollfd = @splat(poll_slot.empty);

    source.sync(&config);

    try std.testing.expect(source.watcher == null);
    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    for (slots) |slot| try std.testing.expectEqual(poll_slot.unused_fd, slot.fd);
    try std.testing.expect(!source.process(&slots));
}
