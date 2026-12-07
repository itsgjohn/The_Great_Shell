// SPDX-License-Identifier: GPL-3.0-or-later
//! SIGINT and SIGTERM as a file descriptor, so the loop can wait for a stop
//! request like for any other event.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;

/// Returns a file descriptor that becomes readable on SIGINT or SIGTERM, so
/// they can be waited for like any other event. The caller closes it.
pub fn open() !posix.fd_t {
    var stop_signals = posix.sigemptyset();
    posix.sigaddset(&stop_signals, .INT);
    posix.sigaddset(&stop_signals, .TERM);

    // Blocked so they no longer kill the process. They stay blocked afterwards:
    // a repeated signal (`timeout` can send two) must not cut the cleanup off.
    posix.sigprocmask(posix.SIG.BLOCK, &stop_signals, null);
    return posix.signalfd(-1, &stop_signals, linux.SFD.CLOEXEC);
}

test "a stop signal makes the descriptor readable" {
    const signal_fd = try open();
    defer _ = linux.close(signal_fd);
    var poll_fds = [_]posix.pollfd{.{ .fd = signal_fd, .events = posix.POLL.IN, .revents = 0 }};

    try posix.raise(.TERM);

    try std.testing.expectEqual(@as(usize, 1), try posix.poll(&poll_fds, 0));
    // Takes the signal off the queue again, so it does not linger.
    var signal_info: linux.signalfd_siginfo = undefined;
    _ = try posix.read(signal_fd, std.mem.asBytes(&signal_info));
}
