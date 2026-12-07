// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns what a tray item offers (an ARGB32 pixmap, or an icon name that
//! points at a PNG) into a square RGBA picture the bar can blit.

const std = @import("std");
const png = @import("../image/png.zig");
const scale = @import("../image/scale.zig");
const icon_lookup = @import("icon_lookup.zig");
const tray_state = @import("tray_state.zig");

const log = std.log.scoped(.tray);

/// A ready-to-draw icon: `size` x `size` straight-alpha RGBA, owned.
pub const TrayIcon = struct {
    size: u32,
    rgba: []u8,

    /// Frees the pixels with the allocator that made them.
    pub fn deinit(self: *TrayIcon, allocator: std.mem.Allocator) void {
        allocator.free(self.rgba);
        self.* = undefined;
    }
};

/// Builds the icon for `item` at `size` pixels: the pixmap if it has one,
/// else the PNG its icon name points at. Returns null when neither works, and
/// the bar then draws a letter. The caller owns the result.
pub fn load(
    allocator: std.mem.Allocator,
    io: std.Io,
    paths: icon_lookup.SearchPaths,
    item: tray_state.Item,
    size: u32,
) !?TrayIcon {
    if (item.currentPixmap()) |pixmap| {
        if (fromPixmap(allocator, pixmap, size)) |icon| return icon else |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => log.warn("item '{s}': unusable pixmap: {s}", .{ item.properties.id, @errorName(err) }),
        }
    }
    const path = try icon_lookup.findPng(allocator, io, paths, item.properties.icon_theme_path, item.currentIconName()) orelse return null;
    defer allocator.free(path);
    return fromFile(allocator, path, size) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            log.warn("item '{s}': cannot read {s}: {s}", .{ item.properties.id, path, @errorName(err) });
            return null;
        },
    };
}

/// Converts an ARGB32 (alpha byte first) pixmap to RGBA and scales it.
pub fn fromPixmap(allocator: std.mem.Allocator, pixmap: tray_state.Pixmap, size: u32) !TrayIcon {
    if (!pixmap.isConsistent()) return error.InconsistentPixmap;
    const rgba = try allocator.alloc(u8, pixmap.argb_bytes.len);
    defer allocator.free(rgba);
    var offset: usize = 0;
    while (offset < rgba.len) : (offset += tray_state.pixmap_bytes_per_pixel) {
        const argb = pixmap.argb_bytes[offset..][0..4];
        rgba[offset..][0..4].* = .{ argb[1], argb[2], argb[3], argb[0] };
    }
    return .{ .size = size, .rgba = try scale.scaleToSquare(allocator, rgba, pixmap.width, pixmap.height, size) };
}

/// Decodes the PNG at `path` and scales it.
pub fn fromFile(allocator: std.mem.Allocator, path: []const u8, size: u32) !TrayIcon {
    const terminated = try allocator.dupeSentinel(u8, path, 0);
    defer allocator.free(terminated);
    var image = try png.decodeFile(allocator, terminated);
    defer image.deinit(allocator);
    return .{ .size = size, .rgba = try scale.scaleToSquare(allocator, image.rgba, image.width, image.height, size) };
}

test "a pixmap's bytes are reordered from ARGB to RGBA" {
    var argb = [_]u8{ 0xff, 0x10, 0x20, 0x30 };
    const pixmap: tray_state.Pixmap = .{ .width = 1, .height = 1, .argb_bytes = &argb };
    var icon = try fromPixmap(std.testing.allocator, pixmap, 2);
    defer icon.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 16), icon.rgba.len);
    try std.testing.expectEqualSlices(u8, &.{ 0x10, 0x20, 0x30, 0xff }, icon.rgba[0..4]);
}

test "a pixmap with the wrong byte count is refused" {
    var argb = [_]u8{ 0xff, 0x10, 0x20 };
    const pixmap: tray_state.Pixmap = .{ .width = 1, .height = 1, .argb_bytes = &argb };
    try std.testing.expectError(error.InconsistentPixmap, fromPixmap(std.testing.allocator, pixmap, 4));
}

test "a PNG file becomes an icon of the asked size" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "a.png", .data = &png.test_png });
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const length = try tmp.dir.realPathFile(std.testing.io, "a.png", &buffer);

    var icon = try fromFile(std.testing.allocator, buffer[0..length], 4);
    defer icon.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 4), icon.size);
    // Left half is the opaque red pixel, right half the half transparent green.
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, icon.rgba[0..4]);
    try std.testing.expectEqual(@as(u8, 128), icon.rgba[(3 * 4) + 3]);
}
