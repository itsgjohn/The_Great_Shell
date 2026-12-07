// SPDX-License-Identifier: GPL-3.0-or-later
//! The lock screen's password, typed into a fixed buffer that never grows
//! (so no copy is left behind in freed memory) and is wiped with
//! `secureZero` whenever it is cleared. Its bytes are never logged.

const std = @import("std");

/// Longest password kept, in bytes. Longer input is refused, not cut, so a
/// long password is never checked half-typed.
pub const capacity = 256;

/// UTF-8 continuation bytes look like `10xxxxxx`.
const continuation_mask = 0b1100_0000;
const continuation_bits = 0b1000_0000;

/// The typed password.
pub const PasswordField = struct {
    bytes: [capacity]u8 = @splat(0),
    len: usize = 0,

    /// Adds `text` at the end. Returns false, adding nothing, when it does
    /// not fit.
    pub fn append(self: *PasswordField, text: []const u8) bool {
        if (text.len == 0 or text.len > capacity - self.len) return false;
        @memcpy(self.bytes[self.len..][0..text.len], text);
        self.len += text.len;
        return true;
    }

    /// Removes the last character (all bytes of it). Returns false when the
    /// field was already empty.
    pub fn deleteLast(self: *PasswordField) bool {
        if (self.len == 0) return false;
        var new_len = self.len - 1;
        while (new_len > 0 and isContinuation(self.bytes[new_len])) new_len -= 1;
        std.crypto.secureZero(u8, self.bytes[new_len..self.len]);
        self.len = new_len;
        return true;
    }

    /// Wipes the whole buffer. Returns false when it was already empty.
    pub fn clear(self: *PasswordField) bool {
        const had_text = self.len > 0;
        std.crypto.secureZero(u8, &self.bytes);
        self.len = 0;
        return had_text;
    }

    /// The password's bytes; valid until the next change.
    pub fn slice(self: *const PasswordField) []const u8 {
        return self.bytes[0..self.len];
    }

    /// How many characters were typed, for the dots on screen.
    pub fn characterCount(self: *const PasswordField) usize {
        var count: usize = 0;
        for (self.slice()) |byte| {
            if (!isContinuation(byte)) count += 1;
        }
        return count;
    }
};

fn isContinuation(byte: u8) bool {
    return byte & continuation_mask == continuation_bits;
}

const testing = std.testing;

test "typing appends and backspace removes whole characters" {
    var field = PasswordField{};
    try testing.expect(field.append("ab"));
    try testing.expect(field.append("é"));
    try testing.expectEqual(@as(usize, 3), field.characterCount());
    try testing.expect(field.deleteLast());
    try testing.expectEqualStrings("ab", field.slice());
    try testing.expect(field.deleteLast());
    try testing.expect(field.deleteLast());
    try testing.expect(!field.deleteLast());
}

test "clearing wipes every byte" {
    var field = PasswordField{};
    _ = field.append("secret");
    try testing.expect(field.clear());
    try testing.expect(!field.clear());
    for (field.bytes) |byte| try testing.expectEqual(@as(u8, 0), byte);
}

test "backspace wipes the removed bytes" {
    var field = PasswordField{};
    _ = field.append("xy");
    _ = field.deleteLast();
    try testing.expectEqual(@as(u8, 0), field.bytes[1]);
}

test "text that does not fit is refused whole" {
    var field = PasswordField{};
    const almost_full: [capacity - 1]u8 = @splat('a');
    try testing.expect(field.append(&almost_full));
    try testing.expect(!field.append("bc"));
    try testing.expect(field.append("b"));
    try testing.expect(!field.append("c"));
    try testing.expect(!field.append(""));
    try testing.expectEqual(@as(usize, capacity), field.len);
}
