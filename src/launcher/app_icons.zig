// SPDX-License-Identifier: GPL-3.0-or-later
//! The pictures of the apps in the result rows: each desktop file's `Icon`
//! looked up like tray icons (PNG only), scaled once to the row's icon size
//! and kept while the launcher is open. An icon that cannot be found is
//! remembered as missing too, so it is not searched for on every key.

const std = @import("std");
const icon_lookup = @import("../tray/icon_lookup.zig");
const png = @import("../image/png.zig");
const scale = @import("../image/scale.zig");

/// Side of an app icon in a row, in pixels.
pub const icon_side = 28;
/// Bytes of one scaled icon (straight RGBA).
pub const icon_byte_count = icon_side * icon_side * png.bytes_per_pixel;
/// Most icon names remembered; past it new names are not looked up, which
/// bounds memory however much is typed.
const max_cached = 256;

/// Remembered icons by name. Owns the names and pixels; free with `deinit`
/// (or empty with `clear`).
pub const IconCache = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    paths: icon_lookup.SearchPaths,
    /// Side of the scaled icons; the dock sets its own icon size.
    side: u32 = icon_side,
    /// Null pixels mark a name that has no usable PNG.
    icons: std.StringHashMapUnmanaged(?[]u8) = .empty,

    /// Looks in `theme`, then `hicolor`, under the given data folders.
    pub fn init(allocator: std.mem.Allocator, io: std.Io, theme: []const u8, data_dirs: ?[]const u8, home: ?[]const u8) !IconCache {
        return .{
            .allocator = allocator,
            .io = io,
            .paths = try icon_lookup.SearchPaths.init(allocator, theme, data_dirs, home),
        };
    }

    /// Frees every remembered icon and the search paths.
    pub fn deinit(self: *IconCache) void {
        self.clear();
        self.icons.deinit(self.allocator);
        self.paths.deinit();
    }

    /// Forgets every remembered icon, so a closed launcher holds none.
    pub fn clear(self: *IconCache) void {
        var entries = self.icons.iterator();
        while (entries.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            if (entry.value_ptr.*) |pixels| self.allocator.free(pixels);
        }
        self.icons.clearRetainingCapacity();
    }

    /// The scaled pixels of icon `name`, or null when it has none. Looked up
    /// the first time and remembered.
    pub fn get(self: *IconCache, name: []const u8) ?[]const u8 {
        if (name.len == 0) return null;
        if (self.icons.get(name)) |known| return known;
        if (self.icons.count() >= max_cached) return null;
        const pixels = self.load(name) catch |err| blk: {
            // A missing or broken icon only costs the picture; the row
            // then shows the app's first letter.
            std.log.debug("launcher: no icon {s}: {s}", .{ name, @errorName(err) });
            break :blk null;
        };
        self.remember(name, pixels) catch {
            if (pixels) |owned| self.allocator.free(owned);
            return null;
        };
        return pixels;
    }

    fn remember(self: *IconCache, name: []const u8, pixels: ?[]u8) !void {
        const key = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(key);
        try self.icons.put(self.allocator, key, pixels);
    }

    // Returns owned scaled pixels, or null when there is no PNG.
    fn load(self: *IconCache, name: []const u8) !?[]u8 {
        const path = try icon_lookup.findPng(self.allocator, self.io, self.paths, "", name) orelse return null;
        defer self.allocator.free(path);
        const path_z = try self.allocator.dupeSentinel(u8, path, 0);
        defer self.allocator.free(path_z);
        var image = try png.decodeFile(self.allocator, path_z);
        defer image.deinit(self.allocator);
        return try scale.scaleToSquare(self.allocator, image.rgba, image.width, image.height, self.side);
    }
};

test "an unknown icon is remembered as missing" {
    var cache = try IconCache.init(std.testing.allocator, std.testing.io, "hicolor", ".zig-cache/tmp/no-such-data", null);
    defer cache.deinit();
    try std.testing.expect(cache.get("no-such-icon-anywhere") == null);
    try std.testing.expectEqual(@as(u32, 1), cache.icons.count());
    try std.testing.expect(cache.get("") == null);
    cache.clear();
    try std.testing.expectEqual(@as(u32, 0), cache.icons.count());
}
