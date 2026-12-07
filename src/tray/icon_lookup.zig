// SPDX-License-Identifier: GPL-3.0-or-later
//! Finds the PNG file for a tray item's icon name. Only PNG is looked for: an
//! SVG-only icon is not found, and the tray draws a letter instead.

const std = @import("std");

/// The theme every other theme falls back to, as the icon theme spec says.
pub const fallback_theme = "hicolor";
/// Used when `XDG_DATA_DIRS` is unset, as the base directory spec says.
pub const default_data_dirs = "/usr/local/share:/usr/share";
/// Where old programs drop icons with no theme structure.
pub const pixmaps_dir = "/usr/share/pixmaps";

/// Icon sizes to try. The nearest size at or above the 18 px tray icon comes
/// first, because shrinking looks better than enlarging; then the smaller ones.
const size_directories = [_][]const u8{ "22x22", "24x24", "32x32", "36x36", "48x48", "64x64", "96x96", "128x128", "256x256", "16x16" };
/// Folders inside a size directory that hold the icons a tray item names.
const category_directories = [_][]const u8{ "apps", "status", "panel", "devices", "actions" };

/// Where to look. Build it with `SearchPaths.init`; it owns its strings.
pub const SearchPaths = struct {
    allocator: std.mem.Allocator,
    /// The `[tray] icon_theme` name.
    theme: []const u8,
    /// Directories that hold theme folders, best first (`~/.local/share/icons`,
    /// then each `XDG_DATA_DIRS` entry plus `/icons`). Owned.
    theme_roots: [][]u8,

    /// Builds the search list. `data_dirs` is `XDG_DATA_DIRS` (null = the
    /// default) and `home` is `$HOME`. `theme` is borrowed and must outlive
    /// the result. Free with `deinit`.
    pub fn init(allocator: std.mem.Allocator, theme: []const u8, data_dirs: ?[]const u8, home: ?[]const u8) !SearchPaths {
        var roots: std.ArrayList([]u8) = .empty;
        errdefer freeRoots(allocator, &roots);
        if (home) |home_dir| {
            try roots.append(allocator, try std.fs.path.join(allocator, &.{ home_dir, ".local/share/icons" }));
        }
        var entries = std.mem.tokenizeScalar(u8, data_dirs orelse default_data_dirs, ':');
        while (entries.next()) |entry| {
            if (!std.fs.path.isAbsolute(entry)) continue;
            try roots.append(allocator, try std.fs.path.join(allocator, &.{ entry, "icons" }));
        }
        return .{ .allocator = allocator, .theme = theme, .theme_roots = try roots.toOwnedSlice(allocator) };
    }

    /// Frees the directory list.
    pub fn deinit(self: *SearchPaths) void {
        for (self.theme_roots) |root| self.allocator.free(root);
        self.allocator.free(self.theme_roots);
        self.* = undefined;
    }
};

fn freeRoots(allocator: std.mem.Allocator, roots: *std.ArrayList([]u8)) void {
    for (roots.items) |root| allocator.free(root);
    roots.deinit(allocator);
}

/// Looks for `<name>.png`. An absolute `name` is used as it is. Otherwise the
/// item's own `theme_path` is tried first, then the configured theme, then
/// `hicolor`, then `/usr/share/pixmaps`. Returns an owned path, or null when
/// no PNG exists. The caller frees the path.
pub fn findPng(
    allocator: std.mem.Allocator,
    io: std.Io,
    paths: SearchPaths,
    theme_path: []const u8,
    name: []const u8,
) !?[]u8 {
    if (name.len == 0) return null;
    if (std.fs.path.isAbsolute(name)) return try existingFile(allocator, io, &.{name});
    if (theme_path.len > 0) {
        if (try existingFile(allocator, io, &.{ theme_path, name })) |found| return found;
        if (try searchTheme(allocator, io, &.{theme_path}, fallback_theme, name)) |found| return found;
    }
    if (try searchTheme(allocator, io, paths.theme_roots, paths.theme, name)) |found| return found;
    if (!std.mem.eql(u8, paths.theme, fallback_theme)) {
        if (try searchTheme(allocator, io, paths.theme_roots, fallback_theme, name)) |found| return found;
    }
    return existingFile(allocator, io, &.{ pixmaps_dir, name });
}

// Tries every root, size and category of one theme.
fn searchTheme(allocator: std.mem.Allocator, io: std.Io, roots: []const []const u8, theme: []const u8, name: []const u8) !?[]u8 {
    for (size_directories) |size| {
        for (category_directories) |category| {
            for (roots) |root| {
                const found = try existingFile(allocator, io, &.{ root, theme, size, category, name });
                if (found != null) return found;
            }
        }
    }
    return null;
}

// Joins `parts` and `.png` and returns the path when that file exists. An
// absolute name that already ends in ".png" is not given a second extension.
fn existingFile(allocator: std.mem.Allocator, io: std.Io, parts: []const []const u8) !?[]u8 {
    const joined = try std.fs.path.join(allocator, parts);
    errdefer allocator.free(joined);
    const path = if (std.mem.endsWith(u8, joined, ".png")) joined else blk: {
        defer allocator.free(joined);
        break :blk try std.mem.concat(allocator, u8, &.{ joined, ".png" });
    };
    errdefer allocator.free(path);
    std.Io.Dir.cwd().access(io, path, .{}) catch {
        // Not there (or not readable): the normal "try the next place" case.
        allocator.free(path);
        return null;
    };
    return path;
}

// Creates `<root>/<relative>` under a temporary directory, with parents.
fn touch(dir: std.Io.Dir, relative: []const u8) !void {
    if (std.fs.path.dirname(relative)) |parent| try dir.createDirPath(std.testing.io, parent);
    try dir.writeFile(std.testing.io, .{ .sub_path = relative, .data = "x" });
}

fn tmpRoot(tmp: *std.testing.TmpDir, buffer: []u8) ![]const u8 {
    const length = try tmp.dir.realPath(std.testing.io, buffer);
    return buffer[0..length];
}

test "the search list puts home first and skips relative entries" {
    var paths = try SearchPaths.init(std.testing.allocator, "hicolor", "/a:relative:/b", "/home/me");
    defer paths.deinit();
    try std.testing.expectEqual(@as(usize, 3), paths.theme_roots.len);
    try std.testing.expectEqualStrings("/home/me/.local/share/icons", paths.theme_roots[0]);
    try std.testing.expectEqualStrings("/a/icons", paths.theme_roots[1]);
    try std.testing.expectEqualStrings("/b/icons", paths.theme_roots[2]);
}

test "a missing XDG_DATA_DIRS means the default" {
    var paths = try SearchPaths.init(std.testing.allocator, "hicolor", null, null);
    defer paths.deinit();
    try std.testing.expectEqualStrings("/usr/local/share/icons", paths.theme_roots[0]);
    try std.testing.expectEqualStrings("/usr/share/icons", paths.theme_roots[1]);
}

test "the configured theme wins over hicolor and a nearer size wins" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try touch(tmp.dir, "icons/hicolor/22x22/apps/app.png");
    try touch(tmp.dir, "icons/mine/48x48/apps/app.png");
    try touch(tmp.dir, "icons/mine/24x24/status/app.png");
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const data_dir = try tmpRoot(&tmp, &buffer);

    var paths = try SearchPaths.init(std.testing.allocator, "mine", data_dir, null);
    defer paths.deinit();
    const found = (try findPng(std.testing.allocator, std.testing.io, paths, "", "app")).?;
    defer std.testing.allocator.free(found);
    try std.testing.expect(std.mem.endsWith(u8, found, "icons/mine/24x24/status/app.png"));
}

test "hicolor is the fallback and an unknown icon is not found" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try touch(tmp.dir, "icons/hicolor/32x32/apps/app.png");
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const data_dir = try tmpRoot(&tmp, &buffer);

    var paths = try SearchPaths.init(std.testing.allocator, "mine", data_dir, null);
    defer paths.deinit();
    const found = (try findPng(std.testing.allocator, std.testing.io, paths, "", "app")).?;
    defer std.testing.allocator.free(found);
    try std.testing.expect(std.mem.endsWith(u8, found, "icons/hicolor/32x32/apps/app.png"));
    try std.testing.expect(try findPng(std.testing.allocator, std.testing.io, paths, "", "nothing-like-this") == null);
    try std.testing.expect(try findPng(std.testing.allocator, std.testing.io, paths, "", "") == null);
}

test "the item's own theme path is tried first" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try touch(tmp.dir, "own/app.png");
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const own_dir = try std.fs.path.join(std.testing.allocator, &.{ try tmpRoot(&tmp, &buffer), "own" });
    defer std.testing.allocator.free(own_dir);

    var paths = try SearchPaths.init(std.testing.allocator, "hicolor", "/nonexistent", null);
    defer paths.deinit();
    const found = (try findPng(std.testing.allocator, std.testing.io, paths, own_dir, "app")).?;
    defer std.testing.allocator.free(found);
    try std.testing.expect(std.mem.endsWith(u8, found, "own/app.png"));
}

test "an absolute icon name is used as it is" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try touch(tmp.dir, "picture.png");
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const file = try std.fs.path.join(std.testing.allocator, &.{ try tmpRoot(&tmp, &buffer), "picture.png" });
    defer std.testing.allocator.free(file);

    var paths = try SearchPaths.init(std.testing.allocator, "hicolor", "/nonexistent", null);
    defer paths.deinit();
    const found = (try findPng(std.testing.allocator, std.testing.io, paths, "", file)).?;
    defer std.testing.allocator.free(found);
    try std.testing.expectEqualStrings(file, found);
}
