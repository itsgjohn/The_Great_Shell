// SPDX-License-Identifier: GPL-3.0-or-later
//! The monotonic clock in milliseconds, for timers and animations. Unlike
//! the wall clock it never jumps when the time is set.

const std = @import("std");
const linux = std.os.linux;

const nanoseconds_per_millisecond = std.time.ns_per_ms;
const milliseconds_per_second = std.time.ms_per_s;

/// Milliseconds since some fixed point in the past (usually boot).
pub fn nowMs() i64 {
    var now: linux.timespec = undefined;
    // Cannot fail for the monotonic clock with a valid pointer.
    _ = linux.clock_gettime(.MONOTONIC, &now);
    return now.sec * milliseconds_per_second + @divTrunc(now.nsec, nanoseconds_per_millisecond);
}

test "the monotonic clock does not go backwards" {
    const first = nowMs();
    const second = nowMs();
    try std.testing.expect(second >= first);
}
