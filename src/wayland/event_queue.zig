// SPDX-License-Identifier: GPL-3.0-or-later
//! A fixed-size first-in first-out queue for input events. libwayland calls
//! the listeners while events are dispatched; they push here and the event
//! loop pops afterwards. Pointer and keyboard each keep one.

const std = @import("std");

/// A queue of up to `capacity` events of type `Event`. A burst longer than
/// that loses its oldest events, which is harmless for a shell that reacts to
/// the latest clicks and keys.
pub fn EventQueue(comptime Event: type, comptime capacity: usize) type {
    return struct {
        const Self = @This();

        events: [capacity]Event = undefined,
        start: usize = 0,
        length: usize = 0,

        /// Adds an event, dropping the oldest one when the queue is full.
        pub fn push(self: *Self, event: Event) void {
            if (self.length == capacity) {
                self.start = (self.start + 1) % capacity;
                self.length -= 1;
            }
            self.events[(self.start + self.length) % capacity] = event;
            self.length += 1;
        }

        /// Removes and returns the oldest event, or null when there is none.
        pub fn pop(self: *Self) ?Event {
            if (self.length == 0) return null;
            const event = self.events[self.start];
            self.start = (self.start + 1) % capacity;
            self.length -= 1;
            return event;
        }

        /// Forgets every queued event.
        pub fn clear(self: *Self) void {
            self.start = 0;
            self.length = 0;
        }
    };
}

const TestQueue = EventQueue(u32, 4);

test "the queue returns events in order" {
    var queue: TestQueue = .{};
    queue.push(1);
    queue.push(2);
    try std.testing.expectEqual(@as(u32, 1), queue.pop().?);
    try std.testing.expectEqual(@as(u32, 2), queue.pop().?);
    try std.testing.expectEqual(null, queue.pop());
}

test "a full queue drops the oldest event" {
    var queue: TestQueue = .{};
    for (0..5) |index| queue.push(@intCast(index));
    try std.testing.expectEqual(@as(u32, 1), queue.pop().?);
}

test "clear empties the queue" {
    var queue: TestQueue = .{};
    queue.push(7);
    queue.clear();
    try std.testing.expectEqual(null, queue.pop());
}
