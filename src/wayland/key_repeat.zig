// SPDX-License-Identifier: GPL-3.0-or-later
//! Repeats a held key. Wayland leaves repeating to the client: the compositor
//! only says how fast (`repeat_info`). A monotonic timerfd fires first after
//! the delay, then once per repeat, so the event loop can poll it like any
//! other source.

const std = @import("std");
const linux = std.os.linux;

const milliseconds_per_second = std.time.ms_per_s;
const nanoseconds_per_millisecond = std.time.ns_per_ms;

/// Most repeats handed out per wake-up. A loop that stalled for a while
/// should not type a burst of characters afterwards.
pub const max_repeats_per_wake = 4;

/// How fast held keys repeat, as the compositor's `repeat_info` says.
pub const RepeatSettings = struct {
    /// Repeats per second; 0 turns repeating off.
    rate: i32 = default_rate,
    /// Milliseconds from the press to the first repeat.
    delay_ms: i32 = default_delay_ms,

    /// Sway's and most desktops' defaults, used until the compositor says.
    pub const default_rate = 25;
    /// See `default_rate`.
    pub const default_delay_ms = 600;

    /// Milliseconds between two repeats, or null when keys do not repeat.
    pub fn intervalMs(self: RepeatSettings) ?u32 {
        if (self.rate <= 0 or self.delay_ms < 0) return null;
        // At least one millisecond, as a zero interval would stop the timer.
        return @max(1, milliseconds_per_second / @as(u32, @intCast(self.rate)));
    }
};

/// The timer for one keyboard. Holds the key being repeated, if any.
pub const KeyRepeat = struct {
    descriptor: linux.fd_t,
    settings: RepeatSettings = .{},
    /// Linux key code of the held key, or null when nothing repeats.
    held_code: ?u32 = null,

    /// Creates a stopped timer. The caller frees it with `close`.
    pub fn open() !KeyRepeat {
        const flags: linux.TFD = .{ .NONBLOCK = true, .CLOEXEC = true };
        const created = linux.timerfd_create(.MONOTONIC, flags);
        if (linux.errno(created) != .SUCCESS) return error.TimerFailed;
        return .{ .descriptor = @intCast(created) };
    }

    /// Closes the descriptor.
    pub fn close(self: *KeyRepeat) void {
        _ = linux.close(self.descriptor);
        self.descriptor = -1;
    }

    /// The descriptor to poll for readability.
    pub fn fd(self: *const KeyRepeat) linux.fd_t {
        return self.descriptor;
    }

    /// Starts repeating Linux key `code`, replacing any earlier held key.
    pub fn start(self: *KeyRepeat, code: u32) !void {
        const interval_ms = self.settings.intervalMs() orelse return self.stop();
        self.held_code = code;
        try self.arm(@intCast(self.settings.delay_ms), interval_ms);
    }

    /// Stops repeating `code` if it is the held key; other releases leave the
    /// held key repeating, as on other desktops.
    pub fn release(self: *KeyRepeat, code: u32) !void {
        if (self.held_code != code) return;
        try self.stop();
    }

    /// Stops repeating whatever key is held.
    pub fn stop(self: *KeyRepeat) !void {
        self.held_code = null;
        try self.arm(0, 0);
    }

    /// Reads how often the timer fired since the last call (this clears
    /// readability) and returns how many repeats to send, at most
    /// `max_repeats_per_wake`.
    pub fn takeRepeats(self: *KeyRepeat) u32 {
        var expirations: u64 = 0;
        const result = linux.read(self.descriptor, @ptrCast(&expirations), @sizeOf(u64));
        // Nothing pending (EAGAIN) is not an error: the loop may over-poll.
        if (linux.errno(result) != .SUCCESS) return 0;
        if (self.held_code == null) return 0;
        return @intCast(@min(expirations, max_repeats_per_wake));
    }

    // A first expiry of 0 disarms a timerfd. A delay of 0 still has to fire,
    // so it is moved to one millisecond.
    fn arm(self: *KeyRepeat, first_ms: u32, interval_ms: u32) !void {
        const first = if (first_ms == 0 and interval_ms != 0) 1 else first_ms;
        const spec: linux.itimerspec = .{
            .it_value = timespecFromMs(first),
            .it_interval = timespecFromMs(interval_ms),
        };
        const result = linux.timerfd_settime(self.descriptor, .{}, &spec, null);
        if (linux.errno(result) != .SUCCESS) return error.TimerFailed;
    }
};

fn timespecFromMs(milliseconds: u32) linux.timespec {
    return .{
        .sec = @intCast(milliseconds / milliseconds_per_second),
        .nsec = @intCast((milliseconds % milliseconds_per_second) * nanoseconds_per_millisecond),
    };
}

test "the interval follows the rate" {
    try std.testing.expectEqual(@as(?u32, 40), (RepeatSettings{ .rate = 25, .delay_ms = 600 }).intervalMs());
    try std.testing.expectEqual(@as(?u32, 1), (RepeatSettings{ .rate = 5000, .delay_ms = 0 }).intervalMs());
}

test "a rate of zero turns repeating off" {
    try std.testing.expectEqual(@as(?u32, null), (RepeatSettings{ .rate = 0, .delay_ms = 600 }).intervalMs());
}

test "timespecs split seconds and nanoseconds" {
    const spec = timespecFromMs(1250);
    try std.testing.expectEqual(@as(isize, 1), spec.sec);
    try std.testing.expectEqual(@as(isize, 250 * nanoseconds_per_millisecond), spec.nsec);
}

fn waitReadable(descriptor: linux.fd_t, timeout_ms: i32) usize {
    var poll_fds = [_]linux.pollfd{.{ .fd = descriptor, .events = linux.POLL.IN, .revents = 0 }};
    return linux.poll(&poll_fds, poll_fds.len, timeout_ms);
}

test "a held key repeats after the delay and stops on release" {
    var repeat = try KeyRepeat.open();
    defer repeat.close();
    repeat.settings = .{ .rate = 100, .delay_ms = 20 };

    try repeat.start(30);
    try std.testing.expectEqual(@as(usize, 0), waitReadable(repeat.fd(), 0));
    // Slack for a slow machine: the first repeat is due after 20 ms.
    const wait_ms = 500;
    try std.testing.expectEqual(@as(usize, 1), waitReadable(repeat.fd(), wait_ms));
    try std.testing.expect(repeat.takeRepeats() >= 1);

    // Releasing another key keeps the held one going.
    try repeat.release(31);
    try std.testing.expectEqual(@as(?u32, 30), repeat.held_code);

    try repeat.release(30);
    try std.testing.expectEqual(@as(?u32, null), repeat.held_code);
    try std.testing.expectEqual(@as(usize, 0), waitReadable(repeat.fd(), 50));
    try std.testing.expectEqual(@as(u32, 0), repeat.takeRepeats());
}

test "repeats per wake-up are capped" {
    var repeat = try KeyRepeat.open();
    defer repeat.close();
    repeat.settings = .{ .rate = 1000, .delay_ms = 0 };
    try repeat.start(30);
    // Long enough for many more expiries than the cap.
    const stall: linux.timespec = timespecFromMs(50);
    _ = linux.nanosleep(&stall, null);
    try std.testing.expectEqual(@as(u32, max_repeats_per_wake), repeat.takeRepeats());
}
