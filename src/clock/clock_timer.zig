// SPDX-License-Identifier: GPL-3.0-or-later
//! A timerfd that fires on every whole minute (or second), so the clock is
//! redrawn exactly when its text changes and never polled.

const std = @import("std");
const linux = std.os.linux;

const nanoseconds_per_second = std.time.ns_per_s;
const seconds_per_minute = 60;

/// Errors from creating or arming the timer.
pub const Error = error{TimerFailed};

/// One timerfd in the realtime clock. Absolute expiry times mean a clock
/// change (NTP, manual) still lands on a boundary after the next re-arm.
pub const ClockTimer = struct {
    descriptor: linux.fd_t,
    step_seconds: i64,

    /// Creates the timer and arms it for the next boundary: the next whole
    /// second when `with_seconds`, else the next whole minute.
    pub fn open(with_seconds: bool) Error!ClockTimer {
        const flags: linux.TFD = .{ .NONBLOCK = true, .CLOEXEC = true };
        const created = linux.timerfd_create(.REALTIME, flags);
        if (linux.errno(created) != .SUCCESS) return error.TimerFailed;

        var timer: ClockTimer = .{
            .descriptor = @intCast(created),
            .step_seconds = if (with_seconds) 1 else seconds_per_minute,
        };
        timer.arm() catch |err| {
            timer.close();
            return err;
        };
        return timer;
    }

    /// The descriptor to poll for readability.
    pub fn fd(self: *const ClockTimer) linux.fd_t {
        return self.descriptor;
    }

    /// Reads the pending expiry count (this clears readability) and arms the
    /// timer for the next boundary. Returns how many boundaries passed.
    pub fn acknowledge(self: *ClockTimer) Error!u64 {
        var expirations: u64 = 0;
        const result = linux.read(self.descriptor, @ptrCast(&expirations), @sizeOf(u64));
        // Nothing pending (EAGAIN) is not an error: the caller may over-poll.
        if (linux.errno(result) != .SUCCESS) expirations = 0;
        try self.arm();
        return expirations;
    }

    /// Closes the descriptor.
    pub fn close(self: *ClockTimer) void {
        _ = linux.close(self.descriptor);
        self.descriptor = -1;
    }

    // Arms a one-shot timer for the next multiple of `step_seconds`.
    fn arm(self: *ClockTimer) Error!void {
        var now: linux.timespec = undefined;
        if (linux.errno(linux.clock_gettime(.REALTIME, &now)) != .SUCCESS) return error.TimerFailed;

        const deadline: linux.itimerspec = .{
            .it_interval = .{ .sec = 0, .nsec = 0 },
            .it_value = .{ .sec = nextBoundary(now.sec, self.step_seconds), .nsec = 0 },
        };
        const result = linux.timerfd_settime(self.descriptor, .{ .ABSTIME = true }, &deadline, null);
        if (linux.errno(result) != .SUCCESS) return error.TimerFailed;
    }
};

// The first multiple of `step` strictly after `seconds`.
fn nextBoundary(seconds: i64, step: i64) i64 {
    return (@divFloor(seconds, step) + 1) * step;
}

test "the next boundary is strictly in the future" {
    try std.testing.expectEqual(@as(i64, 120), nextBoundary(61, 60));
    try std.testing.expectEqual(@as(i64, 120), nextBoundary(60, 60));
    try std.testing.expectEqual(@as(i64, 8), nextBoundary(7, 1));
}

test "a seconds timer fires within a second and re-arms" {
    var timer = try ClockTimer.open(true);
    defer timer.close();

    // One boundary is at most a second away; allow slack for a slow machine.
    const wait_milliseconds = 1500;
    var poll_fds = [_]linux.pollfd{.{ .fd = timer.fd(), .events = linux.POLL.IN, .revents = 0 }};
    const ready = linux.poll(&poll_fds, poll_fds.len, wait_milliseconds);
    try std.testing.expectEqual(@as(usize, 1), ready);

    try std.testing.expect(try timer.acknowledge() >= 1);

    // After acknowledging, nothing is pending until the next boundary.
    poll_fds[0].revents = 0;
    try std.testing.expectEqual(@as(usize, 0), linux.poll(&poll_fds, poll_fds.len, 0));
}

test "a minute timer is armed but not yet readable" {
    var timer = try ClockTimer.open(false);
    defer timer.close();
    var poll_fds = [_]linux.pollfd{.{ .fd = timer.fd(), .events = linux.POLL.IN, .revents = 0 }};
    // Flaky only if the test starts within a millisecond of a minute boundary.
    try std.testing.expectEqual(@as(usize, 0), linux.poll(&poll_fds, poll_fds.len, 0));
}
