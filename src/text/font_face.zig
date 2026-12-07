// SPDX-License-Identifier: GPL-3.0-or-later
//! FreeType: loads a font file at a pixel size, reports its line measures and
//! turns single glyphs into coverage bitmaps.

const std = @import("std");
const c = @import("text_c");
const font_finder = @import("font_finder.zig");
const FontFile = font_finder.FontFile;

/// FreeType and HarfBuzz give lengths in 26.6 fixed point: this many units make
/// one pixel.
pub const units_per_pixel = 64;

/// The vertical measures of a face, in whole pixels.
pub const Metrics = struct {
    /// How far glyphs reach above the baseline.
    ascent: i32,
    /// How far glyphs reach below the baseline, as a positive number.
    descent: i32,
    /// The distance from one baseline to the next.
    line_height: i32,
};

/// The picture of one glyph: how much of each pixel the shape covers.
pub const GlyphBitmap = struct {
    width: u32,
    height: u32,
    /// Distance from the pen position right to the bitmap's left edge.
    left: i32,
    /// Distance from the baseline up to the bitmap's top edge.
    top: i32,
    /// `width * height` bytes, row by row without padding.
    coverage: []u8,

    /// Frees the coverage; pass the allocator that rendered the glyph.
    pub fn deinit(self: GlyphBitmap, allocator: std.mem.Allocator) void {
        allocator.free(self.coverage);
    }
};

/// An instance of FreeType. It must outlive every face opened with it.
pub const FontLibrary = struct {
    /// C handle, used only by the files that import `text_c`.
    handle: c.FT_Library,

    /// Starts FreeType. The caller ends it with `deinit`.
    pub fn init() !FontLibrary {
        var handle: c.FT_Library = null;
        if (c.FT_Init_FreeType(&handle) != 0) return error.FreeTypeInitFailed;
        return .{ .handle = handle };
    }

    /// Shuts FreeType down.
    pub fn deinit(self: FontLibrary) void {
        // Fails only for a handle that is not a library, which `init` rules out.
        _ = c.FT_Done_FreeType(self.handle);
    }
};

/// One font at one pixel size.
pub const FontFace = struct {
    /// C handle, used only by the files that import `text_c`.
    handle: c.FT_Face,

    /// Loads `font_file` so that its em square is `pixel_size` pixels high. The
    /// caller releases the face with `close`; `font_file` may be freed at once.
    pub fn open(library: FontLibrary, font_file: FontFile, pixel_size: u32) !FontFace {
        var handle: c.FT_Face = null;
        if (c.FT_New_Face(library.handle, font_file.path.ptr, font_file.index, &handle) != 0) {
            return error.FontOpenFailed;
        }
        const face: FontFace = .{ .handle = handle };
        errdefer face.close();

        // Width 0 means "the same as the height".
        if (c.FT_Set_Pixel_Sizes(handle, 0, pixel_size) != 0) return error.FontSizeNotSupported;
        return face;
    }

    /// Releases the face.
    pub fn close(self: FontFace) void {
        // Fails only for a handle that is not a face, which `open` rules out.
        _ = c.FT_Done_Face(self.handle);
    }

    /// Returns the vertical measures at the face's size.
    pub fn metrics(self: FontFace) Metrics {
        const size = self.handle.*.size.*.metrics;
        const ascent = pixelsRoundedUp(size.ascender);
        // FreeType counts downwards as negative.
        const descent = pixelsRoundedUp(-size.descender);
        return .{
            .ascent = ascent,
            .descent = descent,
            // Rounding the two up may otherwise make a line too low for them.
            .line_height = @max(pixelsRoundedUp(size.height), ascent + descent),
        };
    }

    /// Returns the glyph the face uses for `codepoint`, or 0, its "missing
    /// character" glyph.
    pub fn glyphIndex(self: FontFace, codepoint: u21) u32 {
        return c.FT_Get_Char_Index(self.handle, codepoint);
    }

    /// Draws one glyph in 8-bit grayscale. The caller frees the result with
    /// `GlyphBitmap.deinit`.
    pub fn renderGlyph(self: FontFace, allocator: std.mem.Allocator, glyph_index: u32) !GlyphBitmap {
        if (c.FT_Load_Glyph(self.handle, glyph_index, c.FT_LOAD_DEFAULT) != 0) {
            return error.GlyphLoadFailed;
        }
        // The face has one slot, which holds the glyph until the next load.
        const slot = self.handle.*.glyph;
        if (c.FT_Render_Glyph(slot, c.FT_RENDER_MODE_NORMAL) != 0) return error.GlyphRenderFailed;

        const bitmap = slot.*.bitmap;
        return .{
            .width = bitmap.width,
            .height = bitmap.rows,
            .left = slot.*.bitmap_left,
            .top = slot.*.bitmap_top,
            .coverage = try copyCoverage(allocator, bitmap),
        };
    }
};

// Converts a 26.6 length to whole pixels, rounding up so nothing gets cut off.
fn pixelsRoundedUp(length: c.FT_Pos) i32 {
    return @intCast(std.math.divCeil(c.FT_Pos, length, units_per_pixel) catch unreachable);
}

// Copies FreeType's bitmap into memory of our own, dropping the padding that
// may follow each row (`pitch` is the full length of a row).
fn copyCoverage(allocator: std.mem.Allocator, bitmap: c.FT_Bitmap) ![]u8 {
    const width: usize = bitmap.width;
    const height: usize = bitmap.rows;
    // A space has no pixels, and then FreeType gives no buffer either.
    if (width == 0 or height == 0) return allocator.alloc(u8, 0);
    if (bitmap.pixel_mode != c.FT_PIXEL_MODE_GRAY or bitmap.pitch < 0) {
        return error.UnsupportedGlyphFormat;
    }

    const coverage = try allocator.alloc(u8, width * height);
    const pitch: usize = @intCast(bitmap.pitch);
    for (0..height) |row| {
        @memcpy(coverage[row * width ..][0..width], bitmap.buffer[row * pitch ..][0..width]);
    }
    return coverage;
}

const test_pixel_size = 16;

// A face of whatever font stands in for the shell's default family.
const TestFace = struct {
    library: FontLibrary,
    face: FontFace,

    fn open() !TestFace {
        const font_file = try font_finder.findFont(std.testing.allocator, "Space Grotesk");
        defer font_file.deinit(std.testing.allocator);

        const library = try FontLibrary.init();
        errdefer library.deinit();
        return .{ .library = library, .face = try FontFace.open(library, font_file, test_pixel_size) };
    }

    fn close(self: TestFace) void {
        self.face.close();
        self.library.deinit();
    }
};

test "a face reports measures that fit in a line" {
    const test_face = try TestFace.open();
    defer test_face.close();

    const metrics = test_face.face.metrics();

    try std.testing.expect(metrics.ascent > 0);
    try std.testing.expect(metrics.descent >= 0);
    try std.testing.expect(metrics.line_height >= metrics.ascent + metrics.descent);
}

test "a letter renders into a bitmap with ink in it" {
    const test_face = try TestFace.open();
    defer test_face.close();

    const glyph_index = test_face.face.glyphIndex('A');
    const glyph = try test_face.face.renderGlyph(std.testing.allocator, glyph_index);
    defer glyph.deinit(std.testing.allocator);

    try std.testing.expect(glyph.width > 0);
    try std.testing.expect(glyph.height > 0);
    try std.testing.expectEqual(@as(usize, glyph.width) * glyph.height, glyph.coverage.len);
    try std.testing.expect(std.mem.max(u8, glyph.coverage) > 0);
}

test "a space renders into an empty bitmap" {
    const test_face = try TestFace.open();
    defer test_face.close();

    const glyph_index = test_face.face.glyphIndex(' ');
    const glyph = try test_face.face.renderGlyph(std.testing.allocator, glyph_index);
    defer glyph.deinit(std.testing.allocator);

    try std.testing.expectEqual(@as(usize, 0), glyph.coverage.len);
}

test "a file that is no font is refused" {
    const library = try FontLibrary.init();
    defer library.deinit();
    var path = "/dev/null".*;

    const result = FontFace.open(library, .{ .path = &path, .index = 0 }, test_pixel_size);

    try std.testing.expectError(error.FontOpenFailed, result);
}

test "a 26.6 length rounds up to whole pixels" {
    try std.testing.expectEqual(@as(i32, 2), pixelsRoundedUp(2 * units_per_pixel));
    try std.testing.expectEqual(@as(i32, 3), pixelsRoundedUp(2 * units_per_pixel + 1));
}
