// SPDX-License-Identifier: GPL-3.0-or-later
//! Text copied out of a D-Bus message, which only lives for one callback,
//! into a fixed buffer, so keeping it costs no allocation. The buffer is
//! zero-filled past the text, so two equal texts compare equal byte for byte
//! (`std.meta.eql`), which is how the bars see whether anything changed.

const std = @import("std");

/// A text of at most `capacity` bytes, always followed by a zero byte so it
/// can be handed to the bus as a C string.
pub fn FixedText(comptime capacity: usize) type {
    return struct {
        const Self = @This();

        bytes: [capacity + 1]u8 = @splat(0),
        len: usize = 0,

        /// A text holding `text`, cut like `set` does.
        pub fn of(text: []const u8) Self {
            var fixed = Self{};
            fixed.set(text);
            return fixed;
        }

        /// Stores `text`, cut to the capacity without splitting a UTF-8
        /// character.
        pub fn set(self: *Self, text: []const u8) void {
            const len = cutLength(text, capacity);
            self.bytes = @splat(0);
            @memcpy(self.bytes[0..len], text[0..len]);
            self.len = len;
        }

        /// The stored text, zero-terminated.
        pub fn slice(self: *const Self) [:0]const u8 {
            return self.bytes[0..self.len :0];
        }

        /// True when no text is stored.
        pub fn isEmpty(self: *const Self) bool {
            return self.len == 0;
        }
    };
}

// The longest prefix of `text` of at most `limit` bytes that ends on a
// character boundary. UTF-8 continuation bytes look like 0b10xxxxxx.
fn cutLength(text: []const u8, limit: usize) usize {
    if (text.len <= limit) return text.len;
    var len = limit;
    while (len > 0 and (text[len] & 0xc0) == 0x80) len -= 1;
    return len;
}

test "a short text is kept whole and compares equal" {
    const Text = FixedText(8);
    const first = Text.of("abc");
    var second = Text.of("a much longer text");
    second.set("abc");
    try std.testing.expectEqualStrings("abc", first.slice());
    try std.testing.expect(std.meta.eql(first, second));
    try std.testing.expect(Text.of("").isEmpty());
}

test "a long text is cut on a character boundary" {
    const Text = FixedText(4);
    try std.testing.expectEqualStrings("abcd", Text.of("abcdef").slice());
    // "é" is two bytes; cutting at 4 would split the second one.
    try std.testing.expectEqualStrings("aé", Text.of("aéé").slice());
}
