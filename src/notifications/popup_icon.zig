// SPDX-License-Identifier: GPL-3.0-or-later
//! The picture a notification card shows: the sender's `image-data` pixels
//! when it sent some, else its icon name (looked up in the icon theme like
//! tray icons) or file path, decoded as PNG. Scaled once to the card's icon
//! size; anything else (SVG icons, missing files) gives no picture and the
//! card draws its plain fallback.

const std = @import("std");
const icon_lookup = @import("../tray/icon_lookup.zig");
const png = @import("../image/png.zig");
const scale = @import("../image/scale.zig");
const notification_module = @import("notification.zig");

const log = std.log.scoped(.notifications);

/// Side of the square icon on a card, in pixels.
pub const icon_side = 40;
/// Bytes of one card icon (straight RGBA).
pub const icon_byte_count = icon_side * icon_side * png.bytes_per_pixel;
/// Senders may give a `file://` URI instead of a plain path.
const file_uri_prefix = "file://";

/// Where named icons are looked for. Owns the search paths; free with
/// `deinit`.
pub const IconFinder = struct {
    io: std.Io,
    paths: icon_lookup.SearchPaths,

    /// Looks in `theme`, then `hicolor`, under the given data folders.
    pub fn init(allocator: std.mem.Allocator, io: std.Io, theme: []const u8, data_dirs: ?[]const u8, home: ?[]const u8) !IconFinder {
        return .{ .io = io, .paths = try icon_lookup.SearchPaths.init(allocator, theme, data_dirs, home) };
    }

    /// Frees the search paths.
    pub fn deinit(self: *IconFinder) void {
        self.paths.deinit();
    }
};

/// Fills `out` with the card icon of `notification`. Returns false when it
/// has none that can be shown. `finder` is null when no lookup is wanted
/// (then only `image-data` pixels count). `allocator` only holds scratch.
pub fn load(
    allocator: std.mem.Allocator,
    finder: ?*const IconFinder,
    notification: *const notification_module.Notification,
    out: *[icon_byte_count]u8,
) bool {
    if (notification.image) |image| {
        return scaleInto(allocator, image.pixels, image.width, image.height, out);
    }
    const icon_finder = finder orelse return false;
    return loadNamed(allocator, icon_finder, notification.icon.slice(), out) catch |err| {
        // A broken icon only costs the picture, so it is not worth a warning.
        log.debug("notifications: no icon {s}: {s}", .{ notification.icon.slice(), @errorName(err) });
        return false;
    };
}

fn loadNamed(allocator: std.mem.Allocator, finder: *const IconFinder, icon: []const u8, out: *[icon_byte_count]u8) !bool {
    const name = withoutFileUri(icon);
    if (name.len == 0) return false;
    const path = try icon_lookup.findPng(allocator, finder.io, finder.paths, "", name) orelse return false;
    defer allocator.free(path);
    const path_z = try allocator.dupeSentinel(u8, path, 0);
    defer allocator.free(path_z);
    var image = try png.decodeFile(allocator, path_z);
    defer image.deinit(allocator);
    return scaleInto(allocator, image.rgba, image.width, image.height, out);
}

fn scaleInto(allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32, out: *[icon_byte_count]u8) bool {
    const scaled = scale.scaleToSquare(allocator, rgba, width, height, icon_side) catch |err| {
        log.debug("notifications: cannot scale an icon: {s}", .{@errorName(err)});
        return false;
    };
    defer allocator.free(scaled);
    @memcpy(out, scaled);
    return true;
}

/// `icon` without a leading `file://`.
pub fn withoutFileUri(icon: []const u8) []const u8 {
    if (std.mem.startsWith(u8, icon, file_uri_prefix)) return icon[file_uri_prefix.len..];
    return icon;
}

const testing = std.testing;

test "image-data pixels are scaled to the icon size" {
    var notification = notification_module.Notification{};
    defer notification.deinit(testing.allocator);
    const pixels = try testing.allocator.alloc(u8, notification_module.imageByteCount(2, 2));
    @memset(pixels, 0xff);
    notification.image = .{ .width = 2, .height = 2, .pixels = pixels };
    var out: [icon_byte_count]u8 = undefined;
    try testing.expect(load(testing.allocator, null, &notification, &out));
    try testing.expectEqual(@as(u8, 0xff), out[icon_byte_count - 1]);
}

test "a name without a finder gives no icon" {
    var notification = notification_module.Notification{};
    notification.icon = notification_module.IconText.of("dialog-information");
    var out: [icon_byte_count]u8 = undefined;
    try testing.expect(!load(testing.allocator, null, &notification, &out));
}

test "a file URI becomes a path" {
    try testing.expectEqualStrings("/tmp/a.png", withoutFileUri("file:///tmp/a.png"));
    try testing.expectEqualStrings("mail", withoutFileUri("mail"));
}
