// SPDX-License-Identifier: GPL-3.0-or-later
//! A piece of text with a fixed capacity, stored inside its owner. Senders of
//! notifications control the text, so every string is cut to a named size
//! instead of allocating whatever arrives.

const std = @import("std");

/// Text of at most `capacity` bytes. Longer input is cut at a character
/// boundary, so the result is still valid UTF-8 when the input was.
pub fn BoundedText(comptime capacity: usize) type {
    return struct {
        const Self = @This();

        bytes: [capacity]u8 = undefined,
        len: usize = 0,

        /// Copies `text`, cutting it to the capacity.
        pub fn of(text: []const u8) Self {
            var result = Self{};
            const length = cutLength(text, capacity);
            @memcpy(result.bytes[0..length], text[0..length]);
            result.len = length;
            return result;
        }

        /// The text; empty when none was set. Borrows from `self`.
        pub fn slice(self: *const Self) []const u8 {
            return self.bytes[0..self.len];
        }

        /// True when both hold the same text.
        pub fn eql(self: *const Self, other: *const Self) bool {
            return std.mem.eql(u8, self.slice(), other.slice());
        }
    };
}

// How many bytes of `text` fit in `limit` without splitting a UTF-8
// character: continuation bytes (10xxxxxx) are never a place to cut.
fn cutLength(text: []const u8, limit: usize) usize {
    if (text.len <= limit) return text.len;
    var length = limit;
    while (length > 0 and isContinuationByte(text[length])) length -= 1;
    return length;
}

fn isContinuationByte(byte: u8) bool {
    return byte & 0b1100_0000 == 0b1000_0000;
}

test "short text is kept whole" {
    const text = BoundedText(8).of("hello");
    try std.testing.expectEqualStrings("hello", text.slice());
}

test "long text is cut to the capacity" {
    const text = BoundedText(4).of("abcdefgh");
    try std.testing.expectEqualStrings("abcd", text.slice());
}

test "a cut never splits a multi-byte character" {
    // "é" is two bytes; a capacity of 4 would cut the second "é" in half.
    const text = BoundedText(4).of("aéé");
    try std.testing.expectEqualStrings("aé", text.slice());
}

test "empty text and equality" {
    const empty = BoundedText(4){};
    try std.testing.expectEqual(@as(usize, 0), empty.slice().len);
    const first = BoundedText(4).of("ab");
    const second = BoundedText(4).of("ab");
    try std.testing.expect(first.eql(&second));
    try std.testing.expect(!first.eql(&empty));
}
