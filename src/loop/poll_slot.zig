// SPDX-License-Identifier: GPL-3.0-or-later
//! What every loop source shares: an empty poll slot, the "wait forever"
//! timeout, and how two sources' timeouts combine into one `poll` timeout.

const std = @import("std");
const posix = std.posix;

/// `poll` skips a negative descriptor, so this marks a slot as unused.
pub const unused_fd: posix.fd_t = -1;

/// Passed to `poll` to wait for as long as it takes.
pub const wait_forever: i32 = -1;

/// A slot that `poll` skips; sources reset their slots to this when closed.
pub const empty: posix.pollfd = .{ .fd = unused_fd, .events = posix.POLL.IN, .revents = 0 };

/// The shorter of two `poll` timeouts, where `wait_forever` is the longest.
pub fn shorterTimeout(first_ms: i32, second_ms: i32) i32 {
    if (first_ms < 0) return second_ms;
    if (second_ms < 0) return first_ms;
    return @min(first_ms, second_ms);
}

test "waiting forever loses to any real timeout" {
    try std.testing.expectEqual(@as(i32, 5), shorterTimeout(wait_forever, 5));
    try std.testing.expectEqual(@as(i32, 0), shorterTimeout(0, wait_forever));
    try std.testing.expectEqual(@as(i32, 3), shorterTimeout(7, 3));
    try std.testing.expectEqual(wait_forever, shorterTimeout(wait_forever, wait_forever));
}
