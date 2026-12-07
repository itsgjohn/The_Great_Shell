// SPDX-License-Identifier: GPL-3.0-or-later
//! HarfBuzz: turns a string into the glyphs of one face and says where each one
//! goes, with kerning and ligatures applied.

const std = @import("std");
const c = @import("text_c");
const font_finder = @import("font_finder.zig");
const font_face = @import("font_face.zig");
const FontFace = font_face.FontFace;
const FontLibrary = font_face.FontLibrary;

/// Added before dividing, so that 26.6 lengths round to the nearest pixel.
const half_pixel = font_face.units_per_pixel / 2;

/// One glyph of a shaped string. Lengths are whole pixels, and y grows upwards.
pub const ShapedGlyph = struct {
    glyph_index: u32,
    /// How far the pen moves after this glyph.
    x_advance: i32,
    y_advance: i32,
    /// How far this glyph alone is shifted from the pen position.
    x_offset: i32,
    y_offset: i32,
};

/// Shapes strings for one face.
pub const Shaper = struct {
    /// C handles, private to this file.
    font: *c.hb_font_t,
    /// Reused for every string, so its memory is allocated only as it grows.
    buffer: *c.hb_buffer_t,

    /// Prepares shaping for `face`, which must already have its pixel size. The
    /// caller releases the shaper with `deinit`, before the library goes.
    pub fn init(face: FontFace) !Shaper {
        // HarfBuzz reports failure with an inert "empty" object, not with null.
        const font = c.hb_ft_font_create_referenced(face.handle) orelse return error.OutOfMemory;
        errdefer c.hb_font_destroy(font);
        if (font == c.hb_font_get_empty()) return error.OutOfMemory;

        const buffer = c.hb_buffer_create() orelse return error.OutOfMemory;
        errdefer c.hb_buffer_destroy(buffer);
        if (c.hb_buffer_allocation_successful(buffer) == 0) return error.OutOfMemory;

        return .{ .font = font, .buffer = buffer };
    }

    /// Releases the HarfBuzz objects.
    pub fn deinit(self: Shaper) void {
        c.hb_buffer_destroy(self.buffer);
        c.hb_font_destroy(self.font);
    }

    /// Returns the glyphs that show the UTF-8 string `text`, in the order they
    /// appear from left to right. The caller frees the slice.
    pub fn shape(self: *Shaper, allocator: std.mem.Allocator, text: []const u8) ![]ShapedGlyph {
        if (text.len == 0) return allocator.alloc(ShapedGlyph, 0);
        try self.fillBuffer(text);
        c.hb_shape(self.font, self.buffer, null, 0);
        return self.copyGlyphs(allocator);
    }

    // Replaces the buffer's contents with `text`, ready to be shaped.
    fn fillBuffer(self: *Shaper, text: []const u8) !void {
        const length = std.math.cast(c_int, text.len) orelse return error.TextTooLong;
        c.hb_buffer_clear_contents(self.buffer);
        c.hb_buffer_add_utf8(self.buffer, text.ptr, length, 0, length);
        // Works out direction, script and language from the text itself.
        c.hb_buffer_guess_segment_properties(self.buffer);
        if (c.hb_buffer_allocation_successful(self.buffer) == 0) return error.OutOfMemory;
    }

    // Copies the shaped result out of the buffer into our own type.
    fn copyGlyphs(self: *Shaper, allocator: std.mem.Allocator) ![]ShapedGlyph {
        var count: c_uint = 0;
        const infos = c.hb_buffer_get_glyph_infos(self.buffer, &count);
        const positions = c.hb_buffer_get_glyph_positions(self.buffer, &count);

        const glyphs = try allocator.alloc(ShapedGlyph, count);
        for (glyphs, 0..) |*glyph, i| {
            glyph.* = .{
                // After shaping, HarfBuzz's "codepoint" holds the glyph index.
                .glyph_index = infos[i].codepoint,
                .x_advance = nearestPixel(positions[i].x_advance),
                .y_advance = nearestPixel(positions[i].y_advance),
                .x_offset = nearestPixel(positions[i].x_offset),
                .y_offset = nearestPixel(positions[i].y_offset),
            };
        }
        return glyphs;
    }
};

// Converts a 26.6 length to the nearest whole pixel.
fn nearestPixel(length: i32) i32 {
    return @divFloor(length + half_pixel, font_face.units_per_pixel);
}

const test_pixel_size = 16;

test "each letter of a plain word becomes a glyph that moves the pen" {
    const allocator = std.testing.allocator;
    const font_file = try font_finder.findFont(allocator, "sans-serif");
    defer font_file.deinit(allocator);
    const library = try FontLibrary.init();
    defer library.deinit();
    const face = try FontFace.open(library, font_file, test_pixel_size);
    defer face.close();
    var shaper = try Shaper.init(face);
    defer shaper.deinit();

    // Shaped twice, to show that nothing of the first string stays behind.
    allocator.free(try shaper.shape(allocator, "longer text"));
    const glyphs = try shaper.shape(allocator, "Hi");
    defer allocator.free(glyphs);

    try std.testing.expectEqual(@as(usize, 2), glyphs.len);
    try std.testing.expectEqual(face.glyphIndex('H'), glyphs[0].glyph_index);
    try std.testing.expectEqual(face.glyphIndex('i'), glyphs[1].glyph_index);
    for (glyphs) |glyph| try std.testing.expect(glyph.x_advance > 0);
}

test "a 26.6 length rounds to the nearest pixel" {
    try std.testing.expectEqual(@as(i32, 1), nearestPixel(font_face.units_per_pixel + half_pixel - 1));
    try std.testing.expectEqual(@as(i32, 2), nearestPixel(font_face.units_per_pixel + half_pixel));
    try std.testing.expectEqual(@as(i32, -1), nearestPixel(-font_face.units_per_pixel));
}
