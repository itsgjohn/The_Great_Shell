// SPDX-License-Identifier: GPL-3.0-or-later
//! The clock as the event loop sees it: one timer, shared by the bar clock
//! and the desktop clock, open only while either is shown, and the current
//! time text to hand to the bars.

const std = @import("std");
const linux = std.os.linux;
const schema = @import("../config/schema.zig");
const ClockTimer = @import("clock_timer.zig").ClockTimer;
const local_time = @import("local_time.zig");

/// Stands in for "no timer" in a poll list; `poll` skips it.
pub const unused_fd: linux.fd_t = -1;

/// The clock timer, if the config shows a clock.
pub const ClockFeed = struct {
    timer: ?ClockTimer = null,
    /// True when the timer ticks every second instead of every minute.
    ticks_seconds: bool = false,
    /// True when the bar's text includes seconds.
    with_seconds: bool = false,

    /// Opens, re-opens or closes the timer to match `config`. A timer that
    /// cannot be made is logged once here; the clock then stays empty.
    pub fn sync(self: *ClockFeed, config: *const schema.Config) void {
        const bar_wanted = config.bar.shows(.clock);
        const desktop = config.desktop_clock;
        const wanted = bar_wanted or desktop.enabled;
        const ticks_seconds = (bar_wanted and config.clock.seconds) or (desktop.enabled and desktop.face == .analog and desktop.seconds);
        self.with_seconds = config.clock.seconds;
        if (self.timer != null and wanted and ticks_seconds == self.ticks_seconds) return;
        self.close();
        if (!wanted) return;
        self.timer = ClockTimer.open(ticks_seconds) catch |err| {
            std.log.warn("clock: cannot start the timer: {s}", .{@errorName(err)});
            return;
        };
        self.ticks_seconds = ticks_seconds;
    }

    /// Closes the timer, if open.
    pub fn close(self: *ClockFeed) void {
        if (self.timer) |*timer| timer.close();
        self.timer = null;
    }

    /// The descriptor to poll, or `unused_fd` when no clock is shown.
    pub fn fd(self: *const ClockFeed) linux.fd_t {
        const timer = self.timer orelse return unused_fd;
        return timer.fd();
    }

    /// Call when the descriptor is readable: clears it and arms the next tick.
    /// A timer that fails is closed (logged here), which freezes the clock.
    pub fn acknowledge(self: *ClockFeed) void {
        const timer = if (self.timer) |*open_timer| open_timer else return;
        _ = timer.acknowledge() catch |err| {
            std.log.warn("clock: timer failed, the clock stops: {s}", .{@errorName(err)});
            self.close();
        };
    }

    /// Writes the time text into `buffer` and returns it, or null when no
    /// clock is shown or the time cannot be read (logged here).
    pub fn text(self: *const ClockFeed, buffer: *[local_time.buffer_capacity]u8) ?[]const u8 {
        if (self.timer == null) return null;
        return local_time.formatNow(buffer, self.with_seconds) catch |err| {
            std.log.warn("clock: cannot read the time: {s}", .{@errorName(err)});
            return null;
        };
    }
};

test "the timer is open only while a clock is shown" {
    var feed = ClockFeed{};
    defer feed.close();
    var config = schema.Config{};
    feed.sync(&config);
    try std.testing.expect(feed.fd() != unused_fd);
    var buffer: [local_time.buffer_capacity]u8 = undefined;
    try std.testing.expectEqual(@as(usize, "HH:MM".len), feed.text(&buffer).?.len);

    config.clock.seconds = true;
    feed.sync(&config);
    try std.testing.expectEqual(@as(usize, "HH:MM:SS".len), feed.text(&buffer).?.len);

    config.bar.right = .{};
    feed.sync(&config);
    try std.testing.expectEqual(unused_fd, feed.fd());
    try std.testing.expect(feed.text(&buffer) == null);
}

test "the desktop clock shares the timer and may speed it up" {
    var feed = ClockFeed{};
    defer feed.close();
    var config = schema.Config{};
    config.bar.right = .{};
    config.desktop_clock.enabled = true;
    feed.sync(&config);
    try std.testing.expect(feed.fd() != unused_fd);
    try std.testing.expect(!feed.ticks_seconds);

    config.desktop_clock.face = .analog;
    config.desktop_clock.seconds = true;
    feed.sync(&config);
    try std.testing.expect(feed.ticks_seconds);
    // The bar's text stays minutes: only the desktop face needs the seconds.
    var buffer: [local_time.buffer_capacity]u8 = undefined;
    try std.testing.expectEqual(@as(usize, "HH:MM".len), feed.text(&buffer).?.len);

    config.desktop_clock.enabled = false;
    feed.sync(&config);
    try std.testing.expectEqual(unused_fd, feed.fd());
}
