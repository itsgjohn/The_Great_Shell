// SPDX-License-Identifier: GPL-3.0-or-later
//! The text API of the shell: open a font by family name, measure strings and
//! draw them into a canvas.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;
const Rgb = @import("../theme.zig").Rgb;
const font_finder = @import("font_finder.zig");
const font_face = @import("font_face.zig");
const FontFace = font_face.FontFace;
const FontLibrary = font_face.FontLibrary;
const GlyphBitmap = font_face.GlyphBitmap;
const GlyphCache = @import("glyph_cache.zig").GlyphCache;
const Shaper = @import("shaper.zig").Shaper;
const defaults = @import("defaults.zig");

/// One font family at one pixel size, ready to draw with.
pub const Font = struct {
    /// Owns the font itself, the cached glyphs and the temporary shaping results.
    allocator: std.mem.Allocator,
    face: FontFace,
    shaper: Shaper,
    cache: GlyphCache,

    /// Opens the font that fits `family` best, `pixel_size` pixels high. The
    /// caller releases it with `close`, before `library` goes.
    pub fn open(
        allocator: std.mem.Allocator,
        library: FontLibrary,
        family: []const u8,
        pixel_size: u32,
    ) !*Font {
        const font_file = try font_finder.findFont(allocator, family);
        defer font_file.deinit(allocator);

        const self = try openFile(allocator, library, font_file, pixel_size);
        // The match may be a stand-in for `family`, so say what is really used.
        std.log.info("text: \"{s}\" at {d} px uses {s}", .{ family, pixel_size, font_file.path });
        return self;
    }

    /// Opens the font stored in `font_file`, `pixel_size` pixels high, for a
    /// caller that has found the file itself. `font_file` may be freed at once;
    /// the font is released with `close`, before `library` goes.
    pub fn openFile(
        allocator: std.mem.Allocator,
        library: FontLibrary,
        font_file: font_finder.FontFile,
        pixel_size: u32,
    ) !*Font {
        const self = try allocator.create(Font);
        errdefer allocator.destroy(self);
        const face = try FontFace.open(library, font_file, pixel_size);
        errdefer face.close();
        const shaper = try Shaper.init(face);
        self.* = .{ .allocator = allocator, .face = face, .shaper = shaper, .cache = .{} };
        return self;
    }

    /// Releases the font and everything it cached.
    pub fn close(self: *Font) void {
        self.cache.deinit(self.allocator);
        self.shaper.deinit();
        self.face.close();
        self.allocator.destroy(self);
    }

    /// Returns the vertical measures, for placing a baseline.
    pub fn metrics(self: *const Font) font_face.Metrics {
        return self.face.metrics();
    }

    /// Returns the width of `text` in pixels: how far drawing it moves the pen.
    pub fn measure(self: *Font, text: []const u8) !u32 {
        const glyphs = try self.shaper.shape(self.allocator, text);
        defer self.allocator.free(glyphs);

        var width: i32 = 0;
        for (glyphs) |glyph| width += glyph.x_advance;
        return @intCast(@max(width, 0));
    }

    /// Draws the UTF-8 string `text` in `colour`, starting at `x` with its
    /// letters standing on `baseline_y`. Parts outside the canvas are cut off.
    pub fn draw(
        self: *Font,
        canvas: Canvas,
        x: i32,
        baseline_y: i32,
        text: []const u8,
        colour: Rgb,
    ) !void {
        const glyphs = try self.shaper.shape(self.allocator, text);
        defer self.allocator.free(glyphs);

        var pen_x = x;
        var pen_y = baseline_y;
        for (glyphs) |glyph| {
            const bitmap = try self.cache.get(self.allocator, self.face, glyph.glyph_index);
            // Shaping counts y upwards, the canvas counts it downwards.
            const left = pen_x + glyph.x_offset + bitmap.left;
            const top = pen_y - glyph.y_offset - bitmap.top;
            blitGlyph(canvas, bitmap, left, top, colour);
            pen_x += glyph.x_advance;
            pen_y -= glyph.y_advance;
        }
    }
};

// Blends a glyph's coverage onto the canvas with its top left corner at `left`,
// `top`.
fn blitGlyph(canvas: Canvas, bitmap: GlyphBitmap, left: i32, top: i32, colour: Rgb) void {
    const width: usize = bitmap.width;
    for (0..bitmap.height) |row| {
        for (0..width) |column| {
            const x = left + @as(i32, @intCast(column));
            const y = top + @as(i32, @intCast(row));
            canvas.blendPixel(x, y, colour, bitmap.coverage[row * width + column]);
        }
    }
}

const test_pixel_size = 16;
const test_width = 64;
const test_height = 32;
const test_baseline = 22;
const black: Rgb = .{ .red = 0, .green = 0, .blue = 0 };
const white: Rgb = .{ .red = 0xff, .green = 0xff, .blue = 0xff };

// The default family at a small size, with a black canvas to draw on.
const TestFont = struct {
    library: FontLibrary,
    font: *Font,
    pixels: [test_width * test_height]u32 = @splat(black.toXrgb()),

    fn open() !TestFont {
        const library = try FontLibrary.init();
        errdefer library.deinit();
        const font = try Font.open(std.testing.allocator, library, defaults.ui_font_family, test_pixel_size);
        return .{ .library = library, .font = font };
    }

    fn close(self: *TestFont) void {
        self.font.close();
        self.library.deinit();
    }

    fn canvas(self: *TestFont) Canvas {
        return .{ .pixels = &self.pixels, .width = test_width, .height = test_height };
    }

    fn inkedPixels(self: *const TestFont) usize {
        return self.pixels.len - std.mem.count(u32, &self.pixels, &.{black.toXrgb()});
    }
};

test "nothing has no width and more letters are wider" {
    var test_font = try TestFont.open();
    defer test_font.close();
    const font = test_font.font;

    try std.testing.expectEqual(@as(u32, 0), try font.measure(""));
    try std.testing.expect(try font.measure("AA") > try font.measure("A"));
}

test "drawing marks pixels only inside the text's box" {
    var test_font = try TestFont.open();
    defer test_font.close();
    const x = 8;

    try test_font.font.draw(test_font.canvas(), x, test_baseline, "Hi", white);

    const right = x + try test_font.font.measure("Hi");
    const metrics = test_font.font.metrics();
    const top = test_baseline - metrics.ascent;
    const bottom = test_baseline + metrics.descent;
    try std.testing.expect(test_font.inkedPixels() > 0);
    for (test_font.pixels, 0..) |pixel, i| {
        if (pixel == black.toXrgb()) continue;
        const column: u32 = @intCast(i % test_width);
        const row: i32 = @intCast(i / test_width);
        try std.testing.expect(column >= x and column < right);
        try std.testing.expect(row >= top and row < bottom);
    }
}

test "text hanging over an edge is cut off" {
    var test_font = try TestFont.open();
    defer test_font.close();

    try test_font.font.draw(test_font.canvas(), test_width, test_baseline, "Hi", white);
    try std.testing.expectEqual(@as(usize, 0), test_font.inkedPixels());

    try test_font.font.draw(test_font.canvas(), -10, test_baseline, "Hi there", white);
    try std.testing.expect(test_font.inkedPixels() > 0);
}

test "drawing a letter again renders nothing new" {
    var test_font = try TestFont.open();
    defer test_font.close();

    try test_font.font.draw(test_font.canvas(), 0, test_baseline, "aaa", white);
    try test_font.font.draw(test_font.canvas(), 0, test_baseline, "a", white);

    try std.testing.expectEqual(@as(usize, 1), test_font.font.cache.misses);
}
