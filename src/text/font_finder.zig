// SPDX-License-Identifier: GPL-3.0-or-later
//! Asks fontconfig which font file to use for a family name.

const std = @import("std");
const c = @import("text_c");

/// Where a font is stored: a file, and which face inside that file.
pub const FontFile = struct {
    path: [:0]u8,
    index: u32,

    /// Frees the path; pass the allocator that `findFont` was given.
    pub fn deinit(self: FontFile, allocator: std.mem.Allocator) void {
        allocator.free(self.path);
    }
};

/// Returns the font that fits `family` best. fontconfig substitutes another
/// font for a family that is not installed, so an error means there is no
/// usable font at all. The caller frees the result with `FontFile.deinit`.
pub fn findFont(allocator: std.mem.Allocator, family: []const u8) !FontFile {
    return find(allocator, family, .any_font);
}

/// Like `findFont`, but fails with `error.FamilyNotInstalled` when fontconfig
/// can only offer a stand-in. Icon fonts need this: a stand-in would draw the
/// icon's name as plain words instead of the icon.
pub fn findInstalledFont(allocator: std.mem.Allocator, family: []const u8) !FontFile {
    return find(allocator, family, .exact_family);
}

const MatchRule = enum { any_font, exact_family };

fn find(allocator: std.mem.Allocator, family: []const u8, rule: MatchRule) !FontFile {
    const family_z = try allocator.dupeSentinel(u8, family, 0);
    defer allocator.free(family_z);

    // A configuration of our own, so nothing stays loaded after the search.
    const config = c.FcInitLoadConfigAndFonts() orelse return error.FontconfigInitFailed;
    defer c.FcConfigDestroy(config);

    const pattern = try createPattern(config, family_z);
    defer c.FcPatternDestroy(pattern);

    var result: c.FcResult = c.FcResultNoMatch;
    const match = c.FcFontMatch(config, pattern, &result) orelse return error.NoFontFound;
    defer c.FcPatternDestroy(match);

    if (rule == .exact_family and !hasFamily(match, family)) return error.FamilyNotInstalled;
    return readFontFile(allocator, match);
}

// Builds the search pattern for `family`, completed with the system's rules and
// defaults as fontconfig requires before matching. The caller destroys it.
fn createPattern(config: *c.FcConfig, family: [:0]const u8) !*c.FcPattern {
    const pattern = c.FcPatternCreate() orelse return error.OutOfMemory;
    errdefer c.FcPatternDestroy(pattern);

    // Added as a value, not parsed, so a "-" in a name keeps its meaning.
    if (c.FcPatternAddString(pattern, c.FC_FAMILY, family.ptr) == 0) return error.OutOfMemory;
    if (c.FcConfigSubstitute(config, pattern, c.FcMatchPattern) == 0) return error.OutOfMemory;
    c.FcDefaultSubstitute(pattern);
    return pattern;
}

// Checks every family name of `match` (a font may list several, such as
// translated names) against `family`, ignoring case as fontconfig does.
fn hasFamily(match: *c.FcPattern, family: []const u8) bool {
    var name_index: c_int = 0;
    while (true) : (name_index += 1) {
        var name: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(match, c.FC_FAMILY, name_index, &name) != c.FcResultMatch) return false;
        if (std.ascii.eqlIgnoreCase(std.mem.span(name), family)) return true;
    }
}

// Copies the file and face index out of `match`, which owns the strings.
fn readFontFile(allocator: std.mem.Allocator, match: *c.FcPattern) !FontFile {
    var path: [*c]c.FcChar8 = null;
    if (c.FcPatternGetString(match, c.FC_FILE, 0, &path) != c.FcResultMatch) {
        return error.NoFontFound;
    }
    var index: c_int = 0;
    if (c.FcPatternGetInteger(match, c.FC_INDEX, 0, &index) != c.FcResultMatch) {
        return error.NoFontFound;
    }

    return .{
        .path = try allocator.dupeSentinel(u8, std.mem.span(path), 0),
        .index = @intCast(index),
    };
}

// Checks that `family` leads to a file that is really there.
fn expectExistingFont(family: []const u8) !void {
    const font_file = try findFont(std.testing.allocator, family);
    defer font_file.deinit(std.testing.allocator);

    try std.Io.Dir.accessAbsolute(std.testing.io, font_file.path, .{});
}

test "a generic family leads to a font file" {
    try expectExistingFont("sans-serif");
}

test "a family that may be missing falls back to another font" {
    try expectExistingFont("Space Grotesk");
    try expectExistingFont("No Such Family 123");
}

test "an installed family is found exactly, a missing one is refused" {
    try std.testing.expectError(
        error.FamilyNotInstalled,
        findInstalledFont(std.testing.allocator, "No Such Family 123"),
    );
    const font_file = findInstalledFont(std.testing.allocator, "material icons") catch |err| switch (err) {
        error.FamilyNotInstalled => return error.SkipZigTest,
        else => return err,
    };
    font_file.deinit(std.testing.allocator);
}
