// SPDX-License-Identifier: GPL-3.0-or-later
//! The pictures of the overview's windows: a window's app id names its
//! desktop file (`<app id>.desktop`, case ignored), whose `Icon` is looked
//! up through the launcher's app index and icon cache. Without a desktop
//! file the app id itself is tried as an icon name. Everything is loaded on
//! open and freed on close, so a closed overview holds no pictures.

const std = @import("std");
const app_index = @import("../launcher/app_index.zig");
const app_icons = @import("../launcher/app_icons.zig");
const Entry = @import("../launcher/desktop_entry.zig").Entry;
const mango_clients = @import("../mango/mango_clients.zig");

const desktop_suffix = ".desktop";

/// The icon name for a window with app id `app_id`, given the indexed
/// apps: the matching desktop file's `Icon`, else the app id.
pub fn iconNameFor(entries: []const Entry, app_id: []const u8) []const u8 {
    for (entries) |entry| {
        if (entry.icon.len == 0) continue;
        if (!std.mem.endsWith(u8, entry.id, desktop_suffix)) continue;
        const stem = entry.id[0 .. entry.id.len - desktop_suffix.len];
        if (std.ascii.eqlIgnoreCase(stem, app_id)) return entry.icon;
    }
    return app_id;
}

/// The apps and icons the overview looks pictures up in, and the pictures
/// of the windows shown. Free with `deinit`.
pub const OverviewIcons = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    locations: app_index.Locations,
    index: ?app_index.AppIndex = null,
    cache: ?app_icons.IconCache = null,
    /// Each client's pixels by client list index; borrowed from `cache`.
    pixels: [mango_clients.max_clients]?[]const u8 = @splat(null),

    /// Nothing loaded yet; `allocator` frees what is loaded later.
    pub fn init(allocator: std.mem.Allocator, io: std.Io, locations: app_index.Locations) OverviewIcons {
        return .{ .allocator = allocator, .io = io, .locations = locations };
    }

    /// Frees the index and the pictures.
    pub fn deinit(self: *OverviewIcons) void {
        self.pixels = @splat(null);
        if (self.cache) |*cache| cache.deinit();
        self.cache = null;
        if (self.index) |*index| index.deinit();
        self.index = null;
    }

    /// Looks up a picture for every client in `clients`, reading the apps
    /// and opening the icon cache in `theme` first if needed. A failure
    /// only costs the pictures (letter tiles are drawn instead).
    pub fn fill(self: *OverviewIcons, clients: *const mango_clients.ClientList, theme: []const u8) void {
        self.pixels = @splat(null);
        self.load(theme) catch |err| {
            std.log.warn("overview: no app icons: {s}", .{@errorName(err)});
            return;
        };
        const entries = if (self.index) |index| index.entries else &.{};
        const cache = &(self.cache orelse return);
        for (clients.slice(), 0..) |*client, position| {
            const app_id = client.app_id.slice();
            if (app_id.len == 0) continue;
            self.pixels[position] = cache.get(iconNameFor(entries, app_id));
        }
    }

    fn load(self: *OverviewIcons, theme: []const u8) !void {
        if (self.index == null) {
            self.index = app_index.AppIndex.init(self.allocator);
            try self.index.?.load(self.io, self.locations);
        }
        if (self.cache == null) {
            self.cache = try app_icons.IconCache.init(self.allocator, self.io, theme, self.locations.data_dirs, self.locations.home);
        }
    }
};

const testing = std.testing;

test "an app id finds its desktop file's icon, else names the icon itself" {
    const entries = [_]Entry{
        .{ .id = "org.gnome.TextEditor.desktop", .name = "Text Editor", .exec = "x", .icon = "text-editor" },
        .{ .id = "firefox.desktop", .name = "Firefox", .exec = "x", .icon = "firefox-esr" },
        .{ .id = "blank.desktop", .name = "Blank", .exec = "x" },
    };
    try testing.expectEqualStrings("text-editor", iconNameFor(&entries, "org.gnome.texteditor"));
    try testing.expectEqualStrings("firefox-esr", iconNameFor(&entries, "firefox"));
    try testing.expectEqualStrings("blank", iconNameFor(&entries, "blank"));
    try testing.expectEqualStrings("foot", iconNameFor(&entries, "foot"));
}

test "without apps or icons the windows get no pictures" {
    var icons = OverviewIcons.init(testing.allocator, testing.io, .{ .data_home = ".zig-cache/tmp/no-such-overview-data", .data_dirs = ".zig-cache/tmp/no-such-overview-data" });
    defer icons.deinit();
    var clients = mango_clients.ClientList{};
    _ = try clients.applyLine(testing.allocator, "{\"clients\":[{\"id\":1,\"appid\":\"foot\",\"tags\":[1]}]}");
    icons.fill(&clients, "hicolor");
    try testing.expect(icons.pixels[0] == null);
    try testing.expect(icons.index != null and icons.cache != null);
}
