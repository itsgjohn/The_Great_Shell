// SPDX-License-Identifier: GPL-3.0-or-later
//! The list of installed apps: reads every `.desktop` file under the
//! `applications` folders of the XDG data directories, keeps the ones the
//! launcher should show, and notices when a folder changed so the list can
//! be rebuilt.

const std = @import("std");
const desktop_entry = @import("desktop_entry.zig");

const Entry = desktop_entry.Entry;

/// Most apps indexed; more are ignored.
const max_entries = 4096;
/// Largest `.desktop` file read, in bytes.
const max_file_bytes = 64 * 1024;
/// Deepest sub-folder of `applications` searched (`kde/foo.desktop` is depth 1).
const max_folder_depth = 3;
/// Most `applications` folders searched.
const max_folders = 16;
const desktop_suffix = ".desktop";

/// The environment the search depends on, as plain text so tests can set it.
pub const Locations = struct {
    /// `$XDG_DATA_HOME`, null when unset.
    data_home: ?[]const u8 = null,
    /// `$HOME`, used when `data_home` is unset.
    home: ?[]const u8 = null,
    /// `$XDG_DATA_DIRS`, null when unset.
    data_dirs: ?[]const u8 = null,
    /// `$XDG_CURRENT_DESKTOP`, for `OnlyShowIn` and `NotShowIn`.
    current_desktop: []const u8 = "",
};

/// Default `XDG_DATA_DIRS` of the specification.
const default_data_dirs = "/usr/local/share:/usr/share";

/// A searched folder and the modification time seen when it was read, so
/// `isStale` can compare later. `modified` is null for a missing folder.
const WatchedFolder = struct {
    path: []const u8,
    modified: ?i96,
};

/// The indexed apps. All strings live in one arena owned by the index.
pub const AppIndex = struct {
    arena: std.heap.ArenaAllocator,
    /// Listed apps, sorted by name (case ignored).
    entries: []const Entry = &.{},
    folders: []const WatchedFolder = &.{},

    /// An empty index; call `load` to fill it. `allocator` must outlive it.
    pub fn init(allocator: std.mem.Allocator) AppIndex {
        return .{ .arena = std.heap.ArenaAllocator.init(allocator) };
    }

    /// Frees everything the index holds.
    pub fn deinit(self: *AppIndex) void {
        self.arena.deinit();
    }

    /// (Re)reads all folders. Earlier folders win over later ones by
    /// desktop-file id, even when the earlier file is hidden: that is how a
    /// user hides a system app.
    pub fn load(self: *AppIndex, io: std.Io, locations: Locations) !void {
        _ = self.arena.reset(.free_all);
        const arena = self.arena.allocator();
        const paths = try folderPaths(arena, locations);

        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var entries: std.ArrayList(Entry) = .empty;
        var folders: std.ArrayList(WatchedFolder) = .empty;
        for (paths) |path| {
            try folders.append(arena, .{ .path = path, .modified = modifiedTime(io, path) });
            try readFolder(arena, io, path, "", 0, locations.current_desktop, &seen, &entries);
        }
        std.mem.sort(Entry, entries.items, {}, byName);
        self.entries = entries.items;
        self.folders = folders.items;
    }

    /// True when a searched folder was added, removed or changed since
    /// `load`. Only the folders themselves are checked, not files inside
    /// sub-folders; that is enough for installs and removals.
    pub fn isStale(self: *const AppIndex, io: std.Io) bool {
        for (self.folders) |folder| {
            if (modifiedTime(io, folder.path) != folder.modified) return true;
        }
        return false;
    }

    /// The listed app with desktop-file id `id`, or null.
    pub fn find(self: *const AppIndex, id: []const u8) ?Entry {
        for (self.entries) |entry| {
            if (std.mem.eql(u8, entry.id, id)) return entry;
        }
        return null;
    }
};

fn byName(_: void, a: Entry, b: Entry) bool {
    return std.ascii.lessThanIgnoreCase(a.name, b.name);
}

/// The `applications` folders to search, user folder first.
fn folderPaths(arena: std.mem.Allocator, locations: Locations) ![]const []const u8 {
    var paths: std.ArrayList([]const u8) = .empty;
    if (userDataFolder(arena, locations)) |folder| try paths.append(arena, try std.fmt.allocPrint(arena, "{s}/applications", .{folder}));
    const data_dirs = if (locations.data_dirs) |text| (if (text.len > 0) text else default_data_dirs) else default_data_dirs;
    var parts = std.mem.tokenizeScalar(u8, data_dirs, ':');
    while (parts.next()) |part| {
        if (paths.items.len >= max_folders) break;
        try paths.append(arena, try std.fmt.allocPrint(arena, "{s}/applications", .{std.mem.trimEnd(u8, part, "/")}));
    }
    return paths.items;
}

fn userDataFolder(arena: std.mem.Allocator, locations: Locations) ?[]const u8 {
    if (locations.data_home) |folder| {
        if (folder.len > 0) return folder;
    }
    const home = locations.home orelse return null;
    if (home.len == 0) return null;
    return std.fmt.allocPrint(arena, "{s}/.local/share", .{home}) catch null;
}

fn modifiedTime(io: std.Io, path: []const u8) ?i96 {
    const stat = std.Io.Dir.cwd().statFile(io, path, .{}) catch return null;
    return stat.mtime.nanoseconds;
}

/// Reads the `.desktop` files of `folder`, then its sub-folders. `prefix` is
/// the id prefix for sub-folders (`kde/a.desktop` has id `kde-a.desktop`).
fn readFolder(
    arena: std.mem.Allocator,
    io: std.Io,
    folder: []const u8,
    prefix: []const u8,
    depth: usize,
    current_desktop: []const u8,
    seen: *std.StringHashMapUnmanaged(void),
    entries: *std.ArrayList(Entry),
) !void {
    var dir = std.Io.Dir.cwd().openDir(io, folder, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var iterator = dir.iterate();
    // A folder that fails half way keeps what was read; one broken file must
    // not hide every app.
    while (iterator.next(io) catch null) |item| {
        if (entries.items.len >= max_entries) return;
        switch (item.kind) {
            .directory => if (depth < max_folder_depth) {
                const sub_path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ folder, item.name });
                const sub_prefix = try std.fmt.allocPrint(arena, "{s}{s}-", .{ prefix, item.name });
                try readFolder(arena, io, sub_path, sub_prefix, depth + 1, current_desktop, seen, entries);
            },
            .file, .sym_link => try readFile(arena, io, dir, prefix, item.name, current_desktop, seen, entries),
            else => {},
        }
    }
}

fn readFile(
    arena: std.mem.Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    prefix: []const u8,
    name: []const u8,
    current_desktop: []const u8,
    seen: *std.StringHashMapUnmanaged(void),
    entries: *std.ArrayList(Entry),
) !void {
    if (!std.mem.endsWith(u8, name, desktop_suffix)) return;
    const id = try std.fmt.allocPrint(arena, "{s}{s}", .{ prefix, name });
    // Mark the id taken before looking inside: a hidden or unusable file in
    // an earlier folder still shadows the same id in a later one.
    const slot = try seen.getOrPut(arena, id);
    if (slot.found_existing) return;

    const text = dir.readFileAlloc(io, name, arena, .limited(max_file_bytes)) catch return;
    const entry = (try desktop_entry.parse(arena, id, text)) orelse return;
    if (!desktop_entry.isListed(entry, current_desktop)) return;
    try entries.append(arena, entry);
}

fn writeFile(tmp: *std.testing.TmpDir, path: []const u8, text: []const u8) !void {
    if (std.fs.path.dirname(path)) |parent| try tmp.dir.createDirPath(std.testing.io, parent);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = path, .data = text });
}

fn appText(name: []const u8, extra: []const u8) [256]u8 {
    var buffer: [256]u8 = @splat(0);
    _ = std.fmt.bufPrint(&buffer, "[Desktop Entry]\nType=Application\nName={s}\nExec={s}\n{s}\n", .{ name, name, extra }) catch unreachable;
    return buffer;
}

fn writeApp(tmp: *std.testing.TmpDir, path: []const u8, name: []const u8, extra: []const u8) !void {
    const buffer = appText(name, extra);
    try writeFile(tmp, path, std.mem.sliceTo(&buffer, 0));
}

fn tmpPath(tmp: *std.testing.TmpDir, buffer: []u8, sub: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, ".zig-cache/tmp/{s}/{s}", .{ tmp.sub_path, sub });
}

test "apps from all folders are listed by name, hidden ones skipped" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeApp(&tmp, "user/applications/zed.desktop", "Zed", "");
    try writeApp(&tmp, "sys1/applications/alpha.desktop", "alpha", "");
    try writeApp(&tmp, "sys2/applications/beta.desktop", "Beta", "");
    try writeApp(&tmp, "sys2/applications/secret.desktop", "Secret", "NoDisplay=true");
    try writeFile(&tmp, "sys2/applications/readme.txt", "not an app");

    var user: [128]u8 = undefined;
    var sys1: [128]u8 = undefined;
    var sys2: [128]u8 = undefined;
    var dirs: [300]u8 = undefined;
    const dirs_text = try std.fmt.bufPrint(&dirs, "{s}:{s}", .{ try tmpPath(&tmp, &sys1, "sys1"), try tmpPath(&tmp, &sys2, "sys2") });

    var index = AppIndex.init(std.testing.allocator);
    defer index.deinit();
    try index.load(std.testing.io, .{ .data_home = try tmpPath(&tmp, &user, "user"), .data_dirs = dirs_text });
    try std.testing.expectEqual(@as(usize, 3), index.entries.len);
    try std.testing.expectEqualStrings("alpha", index.entries[0].name);
    try std.testing.expectEqualStrings("Beta", index.entries[1].name);
    try std.testing.expectEqualStrings("Zed", index.entries[2].name);
    try std.testing.expect(index.find("beta.desktop") != null);
    try std.testing.expect(index.find("secret.desktop") == null);
}

test "an earlier folder wins by id, even when its file is hidden" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeApp(&tmp, "user/applications/same.desktop", "User Version", "");
    try writeApp(&tmp, "sys/applications/same.desktop", "System Version", "");
    try writeApp(&tmp, "user/applications/gone.desktop", "Gone", "Hidden=true");
    try writeApp(&tmp, "sys/applications/gone.desktop", "Gone System", "");

    var user: [128]u8 = undefined;
    var sys: [128]u8 = undefined;
    var index = AppIndex.init(std.testing.allocator);
    defer index.deinit();
    try index.load(std.testing.io, .{ .data_home = try tmpPath(&tmp, &user, "user"), .data_dirs = try tmpPath(&tmp, &sys, "sys") });
    try std.testing.expectEqual(@as(usize, 1), index.entries.len);
    try std.testing.expectEqualStrings("User Version", index.entries[0].name);
}

test "sub-folders give dashed ids and the desktop filter applies" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeApp(&tmp, "sys/applications/kde/tool.desktop", "Tool", "");
    try writeApp(&tmp, "sys/applications/kde-only.desktop", "Kde Only", "OnlyShowIn=KDE;");
    try writeApp(&tmp, "sys/applications/mango-only.desktop", "Mango Only", "OnlyShowIn=mango;");

    var sys: [128]u8 = undefined;
    var index = AppIndex.init(std.testing.allocator);
    defer index.deinit();
    try index.load(std.testing.io, .{ .data_dirs = try tmpPath(&tmp, &sys, "sys"), .current_desktop = "mango" });
    try std.testing.expect(index.find("kde-tool.desktop") != null);
    try std.testing.expect(index.find("mango-only.desktop") != null);
    try std.testing.expect(index.find("kde-only.desktop") == null);
}

test "the user folder falls back to HOME and missing folders are fine" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeApp(&tmp, "home/.local/share/applications/mine.desktop", "Mine", "");
    var home: [128]u8 = undefined;
    var index = AppIndex.init(std.testing.allocator);
    defer index.deinit();
    try index.load(std.testing.io, .{ .home = try tmpPath(&tmp, &home, "home"), .data_dirs = "/nonexistent/one:/nonexistent/two" });
    try std.testing.expectEqual(@as(usize, 1), index.entries.len);
    try std.testing.expectEqualStrings("mine.desktop", index.entries[0].id);
}

test "a changed folder makes the index stale and a reload fixes it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeApp(&tmp, "sys/applications/one.desktop", "One", "");
    var sys: [128]u8 = undefined;
    const locations = Locations{ .data_dirs = try tmpPath(&tmp, &sys, "sys") };
    var index = AppIndex.init(std.testing.allocator);
    defer index.deinit();
    try index.load(std.testing.io, locations);
    try std.testing.expect(!index.isStale(std.testing.io));

    // Folder times can be coarse; wait until the new file changes the time.
    var attempts: u32 = 0;
    while (!index.isStale(std.testing.io) and attempts < 50) : (attempts += 1) {
        std.testing.io.sleep(.fromMilliseconds(20), .awake) catch {}; // a short sleep failing only means we retry sooner
        var name_buffer: [32]u8 = undefined;
        const name = try std.fmt.bufPrint(&name_buffer, "sys/applications/n{d}.desktop", .{attempts});
        try writeApp(&tmp, name, "New", "");
    }
    try std.testing.expect(index.isStale(std.testing.io));
    try index.load(std.testing.io, locations);
    try std.testing.expect(index.entries.len >= 2);
    try std.testing.expect(!index.isStale(std.testing.io));
}
