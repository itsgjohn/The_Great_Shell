// SPDX-License-Identifier: GPL-3.0-or-later
//! Keeps the glyph bitmaps of one face, so each glyph is rasterised only once.

const std = @import("std");
const font_finder = @import("font_finder.zig");
const font_face = @import("font_face.zig");
const FontFace = font_face.FontFace;
const FontLibrary = font_face.FontLibrary;
const GlyphBitmap = font_face.GlyphBitmap;

/// The bitmaps rendered so far, by glyph index. Use one cache per face.
pub const GlyphCache = struct {
    bitmaps: std.AutoHashMapUnmanaged(u32, GlyphBitmap) = .empty,
    /// How many glyphs had to be rendered because they were not yet here.
    misses: usize = 0,

    /// Returns the bitmap of a glyph, rendering it on first use. The cache owns
    /// the coverage; it stays valid until `deinit`. Pass the same allocator to
    /// every call.
    pub fn get(
        self: *GlyphCache,
        allocator: std.mem.Allocator,
        face: FontFace,
        glyph_index: u32,
    ) !GlyphBitmap {
        if (self.bitmaps.get(glyph_index)) |bitmap| return bitmap;

        const bitmap = try face.renderGlyph(allocator, glyph_index);
        errdefer bitmap.deinit(allocator);
        try self.bitmaps.put(allocator, glyph_index, bitmap);
        self.misses += 1;
        return bitmap;
    }

    /// Frees all bitmaps and the table that holds them.
    pub fn deinit(self: *GlyphCache, allocator: std.mem.Allocator) void {
        var bitmaps = self.bitmaps.valueIterator();
        while (bitmaps.next()) |bitmap| bitmap.deinit(allocator);
        self.bitmaps.deinit(allocator);
    }
};

const test_pixel_size = 16;

test "a glyph is rendered only once" {
    const allocator = std.testing.allocator;
    const font_file = try font_finder.findFont(allocator, "sans-serif");
    defer font_file.deinit(allocator);
    const library = try FontLibrary.init();
    defer library.deinit();
    const face = try FontFace.open(library, font_file, test_pixel_size);
    defer face.close();
    var cache: GlyphCache = .{};
    defer cache.deinit(allocator);

    const first = try cache.get(allocator, face, face.glyphIndex('A'));
    const second = try cache.get(allocator, face, face.glyphIndex('A'));

    try std.testing.expectEqual(@as(usize, 1), cache.misses);
    try std.testing.expectEqual(first.coverage.ptr, second.coverage.ptr);

    _ = try cache.get(allocator, face, face.glyphIndex('B'));
    try std.testing.expectEqual(@as(usize, 2), cache.misses);
}
