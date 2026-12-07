// SPDX-License-Identifier: GPL-3.0-or-later
//! Reading from the daemon's socket without waiting for ever. Both ends use
//! it, so neither can be hung by a peer that stays silent.

const std = @import("std");
const posix = std.posix;

/// How long either end waits for the other's whole message.
pub const default_timeout_ms = 2000;

/// The moment `timeout_ms` from now, to pass to `readBefore`. One deadline for
/// a whole message stops a peer that trickles bytes from stretching the wait.
pub fn deadlineAfter(io: std.Io, timeout_ms: i64) std.Io.Timestamp {
    return std.Io.Clock.awake.now(io).addDuration(.fromMilliseconds(timeout_ms));
}

/// Waits until `stream` has something to read, then reads it into `buffer`,
/// which must not be empty. Returns the number of bytes, 0 once the peer has
/// closed. Fails with `error.Timeout` if `deadline` passes first.
pub fn readBefore(
    io: std.Io,
    stream: std.Io.net.Stream,
    buffer: []u8,
    deadline: std.Io.Timestamp,
) !usize {
    var poll_fds = [_]posix.pollfd{
        .{ .fd = stream.socket.handle, .events = posix.POLL.IN, .revents = 0 },
    };
    const time_left = std.Io.Clock.awake.now(io).durationTo(deadline);
    const wait_ms: i32 = @intCast(@max(time_left.toMilliseconds(), 0));
    if (try posix.poll(&poll_fds, wait_ms) == 0) return error.Timeout;

    var parts = [_][]u8{buffer};
    return stream.read(io, &parts);
}
