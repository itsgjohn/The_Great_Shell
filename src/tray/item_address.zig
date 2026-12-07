// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns the string an item passes to `RegisterStatusNotifierItem` into a
//! bus name plus object path. Items send either their bus name, an object
//! path (the bus name is then the message sender), or `name/path`.

const std = @import("std");

/// The object path items use when they only give a bus name.
pub const default_path = "/StatusNotifierItem";

/// Where one tray item lives on the bus. The slices point into the text
/// passed to `parse`.
pub const ItemAddress = struct {
    service: []const u8,
    path: []const u8,
};

/// Splits a registration string. `sender` is the unique name of whoever sent
/// it, used when the string is only an object path. Returns `null` for text
/// that names no service.
pub fn parse(text: []const u8, sender: []const u8) ?ItemAddress {
    if (text.len == 0) return null;
    if (text[0] == '/') {
        if (sender.len == 0) return null;
        return .{ .service = sender, .path = text };
    }
    const slash_index = std.mem.indexOfScalar(u8, text, '/') orelse
        return .{ .service = text, .path = default_path };
    return .{ .service = text[0..slash_index], .path = text[slash_index..] };
}

/// Joins an address back into the `service/path` form the watcher lists.
/// The caller frees the result with `allocator`.
pub fn format(allocator: std.mem.Allocator, address: ItemAddress) ![:0]u8 {
    return std.fmt.allocPrintSentinel(allocator, "{s}{s}", .{ address.service, address.path }, 0);
}

test "a bare bus name uses the default path" {
    const address = parse(":1.5", ":1.9").?;
    try std.testing.expectEqualStrings(":1.5", address.service);
    try std.testing.expectEqualStrings(default_path, address.path);
}

test "an object path belongs to the sender" {
    const address = parse("/org/ayatana/Item", ":1.9").?;
    try std.testing.expectEqualStrings(":1.9", address.service);
    try std.testing.expectEqualStrings("/org/ayatana/Item", address.path);
}

test "name and path are split at the first slash" {
    const address = parse("org.app.Tray/Some/Path", ":1.9").?;
    try std.testing.expectEqualStrings("org.app.Tray", address.service);
    try std.testing.expectEqualStrings("/Some/Path", address.path);
}

test "empty text and a path without a sender are refused" {
    try std.testing.expect(parse("", ":1.9") == null);
    try std.testing.expect(parse("/path", "") == null);
}

test "format joins service and path" {
    const text = try format(std.testing.allocator, .{ .service = ":1.5", .path = "/Item" });
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings(":1.5/Item", text);
}
