// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the popouts into the loop: the open/close logic of
//! `popout_controller.zig` and the one timer it needs, a timerfd on the
//! monotonic clock. The timer exists only while popouts are on and some
//! shown module has one; the card itself is made only when a popout opens.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const popout_control = @import("../popout/popout_control.zig");
const popout_kind = @import("../popout/popout_kind.zig");
const Controller = @import("../popout/popout_controller.zig").Controller;
const poll_slot = @import("poll_slot.zig");
const nowMs = @import("../anim/monotonic.zig").nowMs;

const log = std.log.scoped(.popout);
const nanoseconds_per_millisecond = std.time.ns_per_ms;
const milliseconds_per_second = std.time.ms_per_s;

/// The popouts as a loop source (see `sources.zig`).
pub const PopoutSource = struct {
    /// Poll slots this source needs: the timer.
    pub const slot_count = 1;

    controller: Controller = .{},
    /// Null while popouts are off.
    timer_fd: ?linux.fd_t = null,

    /// Turns popouts on or off to match `config`. The bars were just
    /// (re)built without a card, so the logic starts closed either way.
    pub fn sync(self: *PopoutSource, config: *const schema.Config) void {
        self.controller = .{};
        if (!isWanted(config)) return self.close();
        if (self.timer_fd != null) return self.arm();
        const flags: linux.TFD = .{ .NONBLOCK = true, .CLOEXEC = true };
        const created = linux.timerfd_create(.MONOTONIC, flags);
        if (linux.errno(created) != .SUCCESS) {
            log.warn("popout: no timer, popouts stay off", .{});
            return;
        }
        self.timer_fd = @intCast(created);
    }

    /// Closes the timer; popouts stay off until the next `sync`.
    pub fn close(self: *PopoutSource) void {
        self.controller = .{};
        const fd = self.timer_fd orelse return;
        _ = linux.close(fd);
        self.timer_fd = null;
    }

    /// Points the slot at the timer; it sets no timeout of its own.
    pub fn setPollFds(self: *PopoutSource, slots: *[slot_count]posix.pollfd) i32 {
        slots[0].fd = self.timer_fd orelse poll_slot.unused_fd;
        return poll_slot.wait_forever;
    }

    /// Lets the logic act on a due timer; true when the bars should be
    /// shown the wanted popout again.
    pub fn process(self: *PopoutSource, slots: *const [slot_count]posix.pollfd) bool {
        if (slots[0].revents == 0) return false;
        const fd = self.timer_fd orelse return false;
        var expirations: u64 = 0;
        // Nothing pending (EAGAIN) only means a spurious wake-up.
        _ = linux.read(fd, @ptrCast(&expirations), @sizeOf(u64));
        self.controller.timerFired(nowMs());
        self.arm();
        return true;
    }

    /// Opens or closes the card to match the logic.
    pub fn show(self: *const PopoutSource, bars: *BarSet) void {
        popout_control.show(bars, self.controller.wanted());
    }

    /// Follows the pointer to `target`; ignored while popouts are off.
    pub fn pointerOver(self: *PopoutSource, target: popout_kind.Target) void {
        if (self.timer_fd == null) return;
        self.controller.pointerOver(target, nowMs());
        self.arm();
    }

    /// A click on a trigger pins or unpins its popout.
    pub fn pressTrigger(self: *PopoutSource, trigger: popout_kind.Trigger) void {
        if (self.timer_fd == null) return;
        self.controller.pressTrigger(trigger);
        self.arm();
    }

    /// Closes the popout, for a click elsewhere or on its close spot.
    pub fn closePopout(self: *PopoutSource) void {
        self.controller.close();
        self.arm();
    }

    // Sets the timer to the logic's deadline, or stops it when there is none.
    fn arm(self: *PopoutSource) void {
        const fd = self.timer_fd orelse return;
        // An all-zero time stops a timerfd.
        var expiry: linux.itimerspec = .{
            .it_interval = .{ .sec = 0, .nsec = 0 },
            .it_value = .{ .sec = 0, .nsec = 0 },
        };
        if (self.controller.deadline_ms) |deadline| expiry.it_value = timespecOf(deadline);
        const result = linux.timerfd_settime(fd, .{ .ABSTIME = true }, &expiry, null);
        if (linux.errno(result) != .SUCCESS) log.warn("popout: cannot set the timer", .{});
    }
};

// Popouts need a bar to hang from and a module that has one.
fn isWanted(config: *const schema.Config) bool {
    if (!config.bar.popouts) return false;
    for (std.enums.values(schema.BarModule)) |module| {
        if (popout_kind.Kind.forModule(module) != null and config.bar.shows(module)) return true;
    }
    return false;
}

// A deadline of 0 would stop the timer, so it is moved to the first instant.
fn timespecOf(milliseconds: i64) linux.timespec {
    const due = @max(milliseconds, 1);
    return .{
        .sec = @divTrunc(due, milliseconds_per_second),
        .nsec = @rem(due, milliseconds_per_second) * nanoseconds_per_millisecond,
    };
}

const testing = std.testing;

test "popouts need a module that has one and the switch on" {
    var config = schema.Config{};
    try testing.expect(!isWanted(&config));
    config.bar.right = schema.ModuleList.of(&.{.battery});
    try testing.expect(isWanted(&config));
    config.bar.popouts = false;
    try testing.expect(!isWanted(&config));
}

test "hovering a trigger fires the timer after the open delay" {
    var source = PopoutSource{};
    defer source.close();
    var config = schema.Config{};
    config.bar.right = schema.ModuleList.of(&.{.battery});
    source.sync(&config);
    var slots: [PopoutSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    _ = source.setPollFds(&slots);
    try testing.expect(slots[0].fd >= 0);

    source.pointerOver(.{ .trigger = .{ .kind = .battery, .bar_index = 0, .centre_x = 0 } });
    const wait_ms = 2000;
    try testing.expectEqual(@as(usize, 1), try posix.poll(&slots, wait_ms));
    try testing.expect(source.process(&slots));
    try testing.expect(source.controller.wanted() != null);
}

test "a config without popouts uses no slot" {
    var source = PopoutSource{};
    defer source.close();
    source.sync(&(schema.Config{}));
    var slots: [PopoutSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    try testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    try testing.expectEqual(poll_slot.unused_fd, slots[0].fd);
}

test "a millisecond deadline becomes seconds and nanoseconds" {
    const spec = timespecOf(2_500);
    try testing.expectEqual(@as(isize, 2), spec.sec);
    try testing.expectEqual(@as(isize, 500 * nanoseconds_per_millisecond), spec.nsec);
}
