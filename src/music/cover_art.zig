// SPDX-License-Identifier: GPL-3.0-or-later
//! The cover art the music popout shows: the PNG file the player names,
//! decoded and scaled once when the path changes, and kept until the next
//! change. Anything that is not a readable PNG gives no picture.

const std = @import("std");
const png = @import("../image/png.zig");
const scale = @import("../image/scale.zig");
const music_state = @import("music_state.zig");

const log = std.log.scoped(.music);

/// Side of the square picture on the card, in pixels.
pub const cover_side = 72;

/// A picture to draw, borrowed from `CoverArt`; empty when there is none.
pub const Cover = struct {
    /// `cover_side` x `cover_side` straight RGBA.
    rgba: []const u8 = &.{},
    /// Changes with every new picture, so a picture that lands at the old
    /// one's address still reads as new.
    generation: u32 = 0,

    /// True when there is a picture to draw.
    pub fn isShown(self: Cover) bool {
        return self.rgba.len != 0;
    }
};

/// The decoded picture of one path. Owns its pixels; free with `deinit`.
pub const CoverArt = struct {
    allocator: std.mem.Allocator,
    path: music_state.ArtPath = .{},
    rgba: ?[]u8 = null,
    generation: u32 = 0,

    /// No picture yet; `allocator` will own the pixels.
    pub fn init(allocator: std.mem.Allocator) CoverArt {
        return .{ .allocator = allocator };
    }

    /// Frees the picture.
    pub fn deinit(self: *CoverArt) void {
        self.clear();
    }

    /// Drops the picture; the next `refresh` decodes again.
    pub fn clear(self: *CoverArt) void {
        if (self.rgba) |rgba| self.allocator.free(rgba);
        self.rgba = null;
        self.path = .{};
    }

    /// Decodes `path` when it differs from the last one; true when the
    /// picture changed. An empty path, or a file that is not a PNG, gives
    /// no picture.
    pub fn refresh(self: *CoverArt, path: music_state.ArtPath) bool {
        if (std.meta.eql(path, self.path)) return false;
        self.clear();
        self.path = path;
        self.generation +%= 1;
        if (path.isEmpty()) return true;
        self.rgba = load(self.allocator, path.slice()) catch |err| {
            log.debug("music: no cover from {s}: {s}", .{ path.slice(), @errorName(err) });
            return true;
        };
        return true;
    }

    /// The picture to draw; valid until the next `refresh` or `deinit`.
    pub fn cover(self: *const CoverArt) Cover {
        const rgba = self.rgba orelse return .{ .generation = self.generation };
        return .{ .rgba = rgba, .generation = self.generation };
    }
};

// Decodes and scales the file; the caller owns the result.
fn load(allocator: std.mem.Allocator, path: [:0]const u8) ![]u8 {
    var image = try png.decodeFile(allocator, path);
    defer image.deinit(allocator);
    return scale.scaleToSquare(allocator, image.rgba, image.width, image.height, cover_side);
}

test "an empty or unreadable path gives no picture" {
    var art = CoverArt.init(std.testing.allocator);
    defer art.deinit();
    try std.testing.expect(!art.refresh(.{}));
    try std.testing.expect(art.refresh(music_state.ArtPath.of("/nonexistent/cover.png")));
    try std.testing.expect(!art.cover().isShown());
    try std.testing.expect(!art.refresh(music_state.ArtPath.of("/nonexistent/cover.png")));
}

test "a PNG file is decoded and scaled to the cover size" {
    var directory = std.testing.tmpDir(.{});
    defer directory.cleanup();
    try directory.dir.writeFile(std.testing.io, .{ .sub_path = "cover.png", .data = &png.test_png });
    var path_buffer: [music_state.path_capacity]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}/cover.png", .{directory.sub_path});
    var art = CoverArt.init(std.testing.allocator);
    defer art.deinit();

    try std.testing.expect(art.refresh(music_state.ArtPath.of(path)));
    const cover = art.cover();
    try std.testing.expect(cover.isShown());
    try std.testing.expectEqual(@as(usize, cover_side * cover_side * 4), cover.rgba.len);
}
