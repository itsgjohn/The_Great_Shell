// SPDX-License-Identifier: GPL-3.0-or-later
//! A one-shot timer on the monotonic clock for a source with a single
//! deadline (the dock's tooltip and hide delays): a timerfd that the loop
//! polls, set to an absolute time in milliseconds or stopped.

const std = @import("std");
const linux = std.os.linux;

const nanoseconds_per_millisecond = std.time.ns_per_ms;
const milliseconds_per_second = std.time.ms_per_s;

/// The timer. Make with `open`; free with `close`.
pub const DeadlineTimer = struct {
    fd: linux.fd_t,

    /// Makes a stopped timer.
    pub fn open() !DeadlineTimer {
        const flags: linux.TFD = .{ .NONBLOCK = true, .CLOEXEC = true };
        const created = linux.timerfd_create(.MONOTONIC, flags);
        if (linux.errno(created) != .SUCCESS) return error.TimerUnavailable;
        return .{ .fd = @intCast(created) };
    }

    /// Frees the timer.
    pub fn close(self: DeadlineTimer) void {
        _ = linux.close(self.fd);
    }

    /// Fires at `deadline_ms` (monotonic milliseconds), or never when null.
    pub fn arm(self: DeadlineTimer, deadline_ms: ?i64) !void {
        // An all-zero time stops a timerfd.
        var expiry: linux.itimerspec = .{
            .it_interval = .{ .sec = 0, .nsec = 0 },
            .it_value = .{ .sec = 0, .nsec = 0 },
        };
        if (deadline_ms) |deadline| expiry.it_value = timespecOf(deadline);
        const result = linux.timerfd_settime(self.fd, .{ .ABSTIME = true }, &expiry, null);
        if (linux.errno(result) != .SUCCESS) return error.TimerUnavailable;
    }

    /// Empties the timer after poll said it fired.
    pub fn drain(self: DeadlineTimer) void {
        var expirations: u64 = 0;
        // Nothing pending (EAGAIN) only means a spurious wake-up.
        _ = linux.read(self.fd, @ptrCast(&expirations), @sizeOf(u64));
    }
};

// A deadline of 0 would stop the timer, so it is moved to the first instant.
fn timespecOf(milliseconds: i64) linux.timespec {
    const due = @max(milliseconds, 1);
    return .{
        .sec = @divTrunc(due, milliseconds_per_second),
        .nsec = @rem(due, milliseconds_per_second) * nanoseconds_per_millisecond,
    };
}

test "a deadline in the past fires at once" {
    const timer = try DeadlineTimer.open();
    defer timer.close();
    try timer.arm(1);
    var slots = [_]std.posix.pollfd{.{ .fd = timer.fd, .events = std.posix.POLL.IN, .revents = 0 }};
    const wait_ms = 2000;
    try std.testing.expectEqual(@as(usize, 1), try std.posix.poll(&slots, wait_ms));
    timer.drain();
    try timer.arm(null);
}

test "milliseconds become seconds and nanoseconds" {
    const spec = timespecOf(2_500);
    try std.testing.expectEqual(@as(isize, 2), spec.sec);
    try std.testing.expectEqual(@as(isize, 500 * nanoseconds_per_millisecond), spec.nsec);
}
