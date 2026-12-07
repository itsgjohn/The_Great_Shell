// SPDX-License-Identifier: GPL-3.0-or-later
//! The status line of the settings window: why the last write was refused,
//! kept in a fixed buffer so the window's state can be copied.

const std = @import("std");

/// Longest message kept; a longer one is cut.
pub const max_message_bytes = 160;

/// The status line; empty means nothing to say.
pub const Message = struct {
    bytes: [max_message_bytes]u8 = undefined,
    len: usize = 0,

    /// A message saying the last write was refused for `reason`.
    pub fn refused(reason: []const u8) Message {
        var message = Message{};
        const length = @min(reason.len, max_message_bytes);
        @memcpy(message.bytes[0..length], reason[0..length]);
        message.len = length;
        return message;
    }

    /// The text; empty when there is none.
    pub fn slice(self: *const Message) []const u8 {
        return self.bytes[0..self.len];
    }
};

test "a long reason is cut to the buffer" {
    const long_reason: [max_message_bytes + 10]u8 = @splat('x');
    try std.testing.expectEqual(@as(usize, max_message_bytes), Message.refused(&long_reason).slice().len);
    try std.testing.expectEqualStrings("number is out of range", Message.refused("number is out of range").slice());
    try std.testing.expectEqualStrings("", (Message{}).slice());
}
