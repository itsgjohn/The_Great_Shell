// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the clock into the loop: one slot for its timer, open only while a
//! bar or the desktop clock shows time, and the time text handed to the bars
//! on each tick. The desktop clock's surfaces are redrawn from here too, so
//! one timer serves both.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const ClockFeed = @import("../clock/clock_feed.zig").ClockFeed;
const local_time = @import("../clock/local_time.zig");
const poll_slot = @import("poll_slot.zig");

/// The clock as a loop source (see `sources.zig` for the shape).
pub const ClockSource = struct {
    /// Poll slots this source needs: the timer.
    pub const slot_count = 1;

    feed: ClockFeed = .{},
    /// The `[desktop_clock]` settings of the last `sync`.
    desktop: schema.DesktopClock = .{},

    /// Opens, re-opens or closes the timer to match `config`.
    pub fn sync(self: *ClockSource, config: *const schema.Config) void {
        self.desktop = config.desktop_clock;
        self.feed.sync(config);
    }

    /// Closes the timer, if open.
    pub fn close(self: *ClockSource) void {
        self.feed.close();
    }

    /// Points the slot at the timer; the timer itself sets no timeout.
    pub fn setPollFds(self: *ClockSource, slots: *[slot_count]posix.pollfd) i32 {
        slots[0].fd = self.feed.fd();
        return poll_slot.wait_forever;
    }

    /// Arms the next tick when the timer fired; true when the bars should
    /// show the time again.
    pub fn process(self: *ClockSource, slots: *const [slot_count]posix.pollfd) bool {
        if (slots[0].revents == 0) return false;
        self.feed.acknowledge();
        if (self.desktop.enabled) std.log.info("desktop_clock: tick", .{});
        return true;
    }

    /// Hands the bars the current time, when a clock is shown, and has the
    /// desktop clock follow its settings and redraw.
    pub fn show(self: *const ClockSource, bars: *BarSet) void {
        bars.overlays.desktop_clock.show(bars.allocator, bars.connection, bars.library, self.desktop);
        var buffer: [local_time.buffer_capacity]u8 = undefined;
        const text = self.feed.text(&buffer) orelse return;
        bars.showClock(text);
    }
};

test "the slot is used only while a clock is shown" {
    var source = ClockSource{};
    defer source.close();
    var slots: [ClockSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    var config = schema.Config{};
    config.bar.right = .{};

    source.sync(&config);
    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    try std.testing.expectEqual(poll_slot.unused_fd, slots[0].fd);

    config.bar.right = schema.ModuleList.of(&.{.clock});
    source.sync(&config);
    _ = source.setPollFds(&slots);
    try std.testing.expect(slots[0].fd >= 0);
    try std.testing.expect(!source.process(&slots));
}
