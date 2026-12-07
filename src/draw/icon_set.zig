// SPDX-License-Identifier: GPL-3.0-or-later
//! Icons drawn from a ligature icon font such as "Material Symbols Rounded":
//! the font turns an icon's name, for example `home`, into one glyph when it
//! is shaped, so drawing an icon is drawing its name as text.

const std = @import("std");
const Canvas = @import("canvas.zig").Canvas;
const Rgb = @import("../theme.zig").Rgb;
const Font = @import("../text/font.zig").Font;
const font_face = @import("../text/font_face.zig");
const FontLibrary = font_face.FontLibrary;
const font_finder = @import("../text/font_finder.zig");

/// Remembers, per icon name, whether the font has an icon for it.
const Knowledge = struct {
    allocator: std.mem.Allocator,
    /// Names are copies owned by this map.
    known: std.StringHashMapUnmanaged(bool) = .empty,

    fn deinit(self: *Knowledge) void {
        var names = self.known.keyIterator();
        while (names.next()) |name| self.allocator.free(name.*);
        self.known.deinit(self.allocator);
    }
};

/// An icon font at one pixel size.
pub const IconSet = struct {
    font: *Font,
    /// Shared by copies of the set; freed by `close`.
    knowledge: *Knowledge,

    /// Opens the icon font `family`, `pixel_size` pixels high. Fails with
    /// `error.FamilyNotInstalled` when fontconfig would only give a stand-in,
    /// because a text font would draw the names as words. The caller closes
    /// the set with `close`, before `library` goes.
    pub fn open(
        allocator: std.mem.Allocator,
        library: FontLibrary,
        family: []const u8,
        pixel_size: u32,
    ) !IconSet {
        const font_file = try font_finder.findInstalledFont(allocator, family);
        defer font_file.deinit(allocator);

        const font = try Font.openFile(allocator, library, font_file, pixel_size);
        errdefer font.close();
        const knowledge = try allocator.create(Knowledge);
        knowledge.* = .{ .allocator = allocator };
        std.log.info("icons: opened {s}", .{font_file.path});
        return .{ .font = font, .knowledge = knowledge };
    }

    /// Releases the font.
    pub fn close(self: IconSet) void {
        const allocator = self.knowledge.allocator;
        self.knowledge.deinit();
        allocator.destroy(self.knowledge);
        self.font.close();
    }

    /// True when the font has an icon called `name`. A real icon name is
    /// shaped into one glyph by the font's ligatures; a name it lacks stays
    /// a row of letters. The answer is remembered, and a missing name is
    /// logged once.
    pub fn has(self: IconSet, name: []const u8) !bool {
        const knowledge = self.knowledge;
        if (knowledge.known.get(name)) |answer| return answer;
        const glyphs = try self.font.shaper.shape(self.font.allocator, name);
        defer self.font.allocator.free(glyphs);
        const answer = glyphs.len == 1;
        const owned_name = try knowledge.allocator.dupe(u8, name);
        errdefer knowledge.allocator.free(owned_name);
        try knowledge.known.put(knowledge.allocator, owned_name, answer);
        if (!answer) std.log.debug("icons: the font has no icon \"{s}\"", .{name});
        return answer;
    }

    /// Draws the icon called `name` in `colour` with its left edge at `x`,
    /// standing on `baseline_y` like a letter would. Draws nothing for a
    /// name the font lacks.
    pub fn draw(self: IconSet, canvas: Canvas, x: i32, baseline_y: i32, name: []const u8, colour: Rgb) !void {
        if (!try self.has(name)) return;
        try self.font.draw(canvas, x, baseline_y, name, colour);
    }

    /// Returns how wide the icon called `name` is in pixels; 0 for a name
    /// the font lacks.
    pub fn width(self: IconSet, name: []const u8) !u32 {
        if (!try self.has(name)) return 0;
        return self.font.measure(name);
    }

    /// Returns the vertical measures, for placing the baseline.
    pub fn metrics(self: IconSet) font_face.Metrics {
        return self.font.metrics();
    }
};

const test_family = "Material Icons";
const test_pixel_size = 24;
const test_side = 32;
const test_baseline = 28;
const black: Rgb = .{ .red = 0, .green = 0, .blue = 0 };
const white: Rgb = .{ .red = 0xff, .green = 0xff, .blue = 0xff };

test "an installed icon font draws an icon" {
    const library = try FontLibrary.init();
    defer library.deinit();
    const icons = IconSet.open(std.testing.allocator, library, test_family, test_pixel_size) catch |err| switch (err) {
        // The test font is an optional package; without it there is nothing to check.
        error.FamilyNotInstalled => return error.SkipZigTest,
        else => return err,
    };
    defer icons.close();

    var pixels: [test_side * test_side]u32 = @splat(black.toXrgb());
    const canvas: Canvas = .{ .pixels = &pixels, .width = test_side, .height = test_side };
    try icons.draw(canvas, 0, test_baseline, "home", white);

    const inked = pixels.len - std.mem.count(u32, &pixels, &.{black.toXrgb()});
    try std.testing.expect(inked > 0);
    // One glyph, roughly square, not four letters side by side.
    try std.testing.expect(try icons.width("home") <= test_pixel_size + test_pixel_size / 2);
}

test "a family that is not installed is refused" {
    const library = try FontLibrary.init();
    defer library.deinit();
    try std.testing.expectError(
        error.FamilyNotInstalled,
        IconSet.open(std.testing.allocator, library, "No Such Icon Font", test_pixel_size),
    );
}

test "a name the font has no icon for is zero wide and draws nothing" {
    const library = try FontLibrary.init();
    defer library.deinit();
    const icons = IconSet.open(std.testing.allocator, library, test_family, test_pixel_size) catch |err| switch (err) {
        error.FamilyNotInstalled => return error.SkipZigTest,
        else => return err,
    };
    defer icons.close();

    const missing = "no_such_icon_name";
    try std.testing.expect(try icons.has("home"));
    try std.testing.expect(!try icons.has(missing));
    try std.testing.expectEqual(@as(u32, 0), try icons.width(missing));

    var pixels: [test_side * test_side]u32 = @splat(black.toXrgb());
    const canvas: Canvas = .{ .pixels = &pixels, .width = test_side, .height = test_side };
    try icons.draw(canvas, 0, test_baseline, missing, white);
    try std.testing.expectEqual(pixels.len, std.mem.count(u32, &pixels, &.{black.toXrgb()}));
}
