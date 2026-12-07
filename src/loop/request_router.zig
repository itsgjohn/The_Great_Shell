// SPDX-License-Identifier: GPL-3.0-or-later
//! The request router: the one place requests between sources are
//! delivered. Sources push requests into a fixed-size queue while they
//! work; after each loop wake the router drains the queue and hands each
//! request to a receiver, which knows which source carries it out.
//!
//! Delivering a request may leave new requests (the power menu asks for a
//! lock, the lock asks for a suspend). Those wait for the next round, so
//! the router repeats until the queue is empty, but never more than
//! `max_rounds` times: two sources that keep asking each other for
//! something must not hang the shell. The queue never allocates; when it
//! is full the request is dropped. Both limits are logged once, as a bug
//! that hits them once usually hits them on every wake.

const std = @import("std");
const Request = @import("request.zig").Request;

/// How many requests can wait at once. One wake rarely produces more than
/// a few; a burst of control centre clicks is the largest case.
pub const capacity = 32;

/// How many rounds one drain runs before it gives up on what is left.
/// Real chains are two or three links long.
pub const max_rounds = 8;

/// The waiting requests, in the order they were pushed.
pub const RequestQueue = struct {
    items: [capacity]Request = undefined,
    len: usize = 0,
    /// Requests lost to a full queue or the round limit, for tests and logs.
    dropped: usize = 0,
    logged_full: bool = false,

    /// Adds `request` at the end. A full queue drops it and returns false.
    pub fn push(self: *RequestQueue, request: Request) bool {
        if (self.len == capacity) {
            self.dropped += 1;
            if (!self.logged_full) {
                self.logged_full = true;
                std.log.warn("requests: queue full, dropping {s}", .{@tagName(request)});
            }
            return false;
        }
        self.items[self.len] = request;
        self.len += 1;
        return true;
    }

    /// The requests waiting now.
    pub fn pending(self: *const RequestQueue) []const Request {
        return self.items[0..self.len];
    }
};

/// Owns the queue and drains it.
pub const RequestRouter = struct {
    queue: RequestQueue = .{},
    logged_round_limit: bool = false,

    /// Leaves `request` for the next drain. Returns false when it was
    /// dropped because the queue is full.
    pub fn push(self: *RequestRouter, request: Request) bool {
        return self.queue.push(request);
    }

    /// Delivers every waiting request, oldest first, by calling
    /// `receiver.deliver(request, &router)`. The receiver may push new
    /// requests; they are delivered in the next round. Stops when the
    /// queue is empty or after `max_rounds` rounds, dropping what is left.
    pub fn drain(self: *RequestRouter, receiver: anytype) void {
        var round: usize = 0;
        while (self.queue.len > 0) : (round += 1) {
            if (round == max_rounds) {
                self.dropLeftovers();
                return;
            }
            self.runRound(receiver);
        }
    }

    // Takes this round's requests out first, so the ones the receiver
    // pushes while they are delivered land in an empty queue.
    fn runRound(self: *RequestRouter, receiver: anytype) void {
        var batch: [capacity]Request = undefined;
        const count = self.queue.len;
        @memcpy(batch[0..count], self.queue.items[0..count]);
        self.queue.len = 0;
        for (batch[0..count]) |request| receiver.deliver(request, self);
    }

    fn dropLeftovers(self: *RequestRouter) void {
        if (!self.logged_round_limit) {
            self.logged_round_limit = true;
            std.log.warn("requests: {d} rounds reached, dropping {d} requests", .{ max_rounds, self.queue.len });
        }
        self.queue.dropped += self.queue.len;
        self.queue.len = 0;
    }
};

// A receiver that records what it got and, for a few requests, asks for
// more, the way real sources would.
const TestReceiver = struct {
    seen: [64]std.meta.Tag(Request) = undefined,
    seen_len: usize = 0,

    fn deliver(self: *TestReceiver, request: Request, router: *RequestRouter) void {
        self.seen[self.seen_len] = request;
        self.seen_len += 1;
        switch (request) {
            // The power menu's choice becomes a lock.
            .show_power_menu => _ = router.push(.{ .lock = .lock }),
            // A request that asks for itself again never ends on its own.
            .windows_changed => _ = router.push(.windows_changed),
            else => {},
        }
    }

    fn tags(self: *const TestReceiver) []const std.meta.Tag(Request) {
        return self.seen[0..self.seen_len];
    }
};

test "requests are delivered in the order they were pushed" {
    var router = RequestRouter{};
    var receiver = TestReceiver{};
    _ = router.push(.volume_changed);
    _ = router.push(.{ .copy_text = "42" });
    _ = router.push(.open_settings);
    router.drain(&receiver);
    try std.testing.expectEqualSlices(
        std.meta.Tag(Request),
        &.{ .volume_changed, .copy_text, .open_settings },
        receiver.tags(),
    );
    try std.testing.expectEqual(@as(usize, 0), router.queue.len);
}

test "a request that produces a request is delivered in the same drain" {
    var router = RequestRouter{};
    var receiver = TestReceiver{};
    _ = router.push(.show_power_menu);
    _ = router.push(.screenshot_saved);
    router.drain(&receiver);
    // The lock comes after everything that was already waiting.
    try std.testing.expectEqualSlices(
        std.meta.Tag(Request),
        &.{ .show_power_menu, .screenshot_saved, .lock },
        receiver.tags(),
    );
    try std.testing.expectEqual(@as(usize, 0), router.queue.dropped);
}

test "a full queue drops the newest request" {
    // The warning is expected here; keep the test output clean.
    const saved_log_level = std.testing.log_level;
    std.testing.log_level = .err;
    defer std.testing.log_level = saved_log_level;
    var router = RequestRouter{};
    for (0..capacity) |_| try std.testing.expect(router.push(.volume_changed));
    try std.testing.expect(!router.push(.open_settings));
    try std.testing.expect(!router.push(.open_settings));
    try std.testing.expectEqual(@as(usize, capacity), router.queue.len);
    try std.testing.expectEqual(@as(usize, 2), router.queue.dropped);
    try std.testing.expect(router.queue.logged_full);
}

test "the round limit stops requests that keep asking for more" {
    // The warning is expected here; keep the test output clean.
    const saved_log_level = std.testing.log_level;
    std.testing.log_level = .err;
    defer std.testing.log_level = saved_log_level;
    var router = RequestRouter{};
    var receiver = TestReceiver{};
    _ = router.push(.windows_changed);
    router.drain(&receiver);
    try std.testing.expectEqual(@as(usize, max_rounds), receiver.seen_len);
    try std.testing.expectEqual(@as(usize, 0), router.queue.len);
    try std.testing.expectEqual(@as(usize, 1), router.queue.dropped);
    try std.testing.expect(router.logged_round_limit);
}

test "draining an empty queue delivers nothing" {
    var router = RequestRouter{};
    var receiver = TestReceiver{};
    router.drain(&receiver);
    try std.testing.expectEqual(@as(usize, 0), receiver.seen_len);
}
