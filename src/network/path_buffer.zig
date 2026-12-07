// SPDX-License-Identifier: GPL-3.0-or-later
//! A D-Bus object path copied out of a message, which only lives for one
//! callback. Fixed size, so keeping one costs no allocation.

const std = @import("std");

/// NetworkManager's "no object" path.
const no_object = "/";
/// Longest object path kept; NetworkManager's are far shorter.
pub const path_capacity = 127;

/// An object path that outlives the message it came from.
pub const PathBuffer = struct {
    bytes: [path_capacity + 1]u8 = @splat(0),
    len: usize = 0,

    /// Stores `text`; a path that does not fit is stored as empty.
    pub fn set(self: *PathBuffer, text: []const u8) void {
        if (text.len > path_capacity) return self.clear();
        @memcpy(self.bytes[0..text.len], text);
        self.bytes[text.len] = 0;
        self.len = text.len;
    }

    /// Forgets the path.
    pub fn clear(self: *PathBuffer) void {
        self.len = 0;
        self.bytes[0] = 0;
    }

    /// The stored path, ready to hand to the bus.
    pub fn slice(self: *const PathBuffer) [:0]const u8 {
        return self.bytes[0..self.len :0];
    }

    /// True for a path that names an object.
    pub fn isObject(self: *const PathBuffer) bool {
        return self.len > 0 and !std.mem.eql(u8, self.slice(), no_object);
    }

    /// True when the stored path is exactly `text`.
    pub fn equals(self: *const PathBuffer, text: []const u8) bool {
        return std.mem.eql(u8, self.slice(), text);
    }
};

test "a path that is too long is dropped" {
    var path = PathBuffer{};
    path.set("/org/freedesktop/NetworkManager/AccessPoint/1");
    try std.testing.expect(path.isObject());
    try std.testing.expectEqualStrings("/org/freedesktop/NetworkManager/AccessPoint/1", path.slice());
    try std.testing.expect(path.equals("/org/freedesktop/NetworkManager/AccessPoint/1"));
    path.set("/");
    try std.testing.expect(!path.isObject());
    const too_long: [path_capacity + 1]u8 = @splat('x');
    path.set(&too_long);
    try std.testing.expect(!path.isObject());
}
