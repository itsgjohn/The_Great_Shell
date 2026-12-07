// SPDX-License-Identifier: GPL-3.0-or-later
//! Small pictures of the image entries for the panel's rows: each PNG is
//! decoded and scaled once, remembered by the hash of its bytes, and all are
//! freed when the panel closes. A picture that cannot be decoded is
//! remembered as missing, so it is not tried again on every key.

const std = @import("std");
const png = @import("../image/png.zig");
const scale = @import("../image/scale.zig");

/// Side of a thumbnail in a row, in pixels.
pub const side = 28;

/// Remembered thumbnails by content hash. Owns the pixels; free with
/// `deinit` (or empty with `clear`).
pub const Thumbnails = struct {
    allocator: std.mem.Allocator,
    /// Null pixels mark a picture that could not be decoded.
    pictures: std.AutoHashMapUnmanaged(u64, ?[]u8) = .empty,

    /// An empty cache; `allocator` owns the pixels.
    pub fn init(allocator: std.mem.Allocator) Thumbnails {
        return .{ .allocator = allocator };
    }

    /// Frees every thumbnail and the table.
    pub fn deinit(self: *Thumbnails) void {
        self.clear();
        self.pictures.deinit(self.allocator);
    }

    /// Forgets every thumbnail, so a closed panel holds none.
    pub fn clear(self: *Thumbnails) void {
        var pictures = self.pictures.valueIterator();
        while (pictures.next()) |pixels| {
            if (pixels.*) |owned| self.allocator.free(owned);
        }
        self.pictures.clearRetainingCapacity();
    }

    /// The `side` x `side` RGBA pixels for the PNG `bytes` (whose hash is
    /// `hash`), or null when it cannot be shown. Made the first time.
    pub fn get(self: *Thumbnails, hash: u64, bytes: []const u8) ?[]const u8 {
        if (self.pictures.get(hash)) |known| return known;
        const pixels = make(self.allocator, bytes) catch |err| blk: {
            // A broken picture only costs its thumbnail; the row shows text.
            std.log.debug("clipboard: no thumbnail: {s}", .{@errorName(err)});
            break :blk null;
        };
        self.pictures.put(self.allocator, hash, pixels) catch {
            if (pixels) |owned| self.allocator.free(owned);
            return null;
        };
        return pixels;
    }
};

fn make(allocator: std.mem.Allocator, bytes: []const u8) !?[]u8 {
    var image = try png.decodeMemory(allocator, bytes);
    defer image.deinit(allocator);
    return try scale.scaleToSquare(allocator, image.rgba, image.width, image.height, side);
}

test "a PNG gets a thumbnail once and a broken one gets none" {
    var cache = Thumbnails.init(std.testing.allocator);
    defer cache.deinit();
    const first = cache.get(1, &png.test_png).?;
    try std.testing.expectEqual(@as(usize, side * side * png.bytes_per_pixel), first.len);
    try std.testing.expectEqual(first.ptr, cache.get(1, &png.test_png).?.ptr);
    try std.testing.expect(cache.get(2, "not a png") == null);
    try std.testing.expectEqual(@as(u32, 2), cache.pictures.count());
    cache.clear();
    try std.testing.expectEqual(@as(u32, 0), cache.pictures.count());
}
