// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the tray into the loop: one slot for its session bus, open only
//! while a bar shows the tray, its icons handed to the bars, and clicks on
//! icons sent to their items.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const tray_service = @import("../tray/tray_service.zig");
const Tray = tray_service.Tray;
const Action = @import("../tray/item_action.zig").Action;
const poll_slot = @import("poll_slot.zig");

/// The tray as a loop source (see `sources.zig` for the shape).
pub const TraySource = struct {
    /// Poll slots this source needs: the bus.
    pub const slot_count = 1;

    io: std.Io,
    /// Owns the tray and its icons while it is open.
    allocator: std.mem.Allocator,
    environment: tray_service.Environment,
    tray: ?*Tray = null,
    /// Set by `setPollFds` when the bus has work due without a readable fd.
    work_due: bool = false,

    /// A closed source; `sync` opens it when the config shows the tray.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: tray_service.Environment) TraySource {
        return .{ .io = io, .allocator = allocator, .environment = environment };
    }

    /// Opens or closes the tray to match `config`.
    pub fn sync(self: *TraySource, config: *const schema.Config) void {
        _ = tray_service.sync(self.allocator, self.io, &self.tray, self.environment, config);
    }

    /// Closes the tray, if open.
    pub fn close(self: *TraySource) void {
        if (self.tray) |tray| tray.close();
        self.tray = null;
    }

    /// Points the slot at the bus and returns how long `poll` may wait:
    /// forever unless the bus has work due (a call timing out, messages
    /// already read).
    pub fn setPollFds(self: *TraySource, slots: *[slot_count]posix.pollfd) i32 {
        slots[0].fd = poll_slot.unused_fd;
        self.work_due = false;
        const tray = self.tray orelse return poll_slot.wait_forever;
        // A failing bus is seen and handled by the next `process`.
        slots[0] = tray.pollFd() catch return self.dueNow();
        const timeout_ms = tray.timeoutMs() catch return self.dueNow();
        self.work_due = timeout_ms >= 0;
        return timeout_ms;
    }

    fn dueNow(self: *TraySource) i32 {
        self.work_due = true;
        return 0;
    }

    /// Lets the tray handle its bus; true when the bars should show it
    /// again. A broken bus closes the tray until the next reload.
    pub fn process(self: *TraySource, slots: *const [slot_count]posix.pollfd) bool {
        const tray = self.tray orelse return false;
        if (slots[0].revents == 0 and !self.work_due) return false;
        return tray.process() catch |err| {
            std.log.warn("tray: stopped: {s}", .{@errorName(err)});
            self.close();
            return true;
        };
    }

    /// Hands the bars the tray icons, or none when the tray is not running.
    pub fn show(self: *const TraySource, bars: *BarSet) void {
        const tray = self.tray orelse return bars.update(.{ .tray = &.{} });
        bars.update(.{ .tray = tray.entries() });
    }

    /// Sends a click or scroll on icon `index` to its item, if the tray runs.
    pub fn send(self: *TraySource, index: usize, action: Action) void {
        const tray = self.tray orelse return;
        tray.send(index, action);
    }
};

test "the default config leaves the tray slot unused" {
    var source = TraySource.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();
    var slots: [TraySource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    const config = schema.Config{};

    source.sync(&config);

    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    try std.testing.expectEqual(poll_slot.unused_fd, slots[0].fd);
    try std.testing.expect(!source.process(&slots));
}
