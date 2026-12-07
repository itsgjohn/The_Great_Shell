// SPDX-License-Identifier: GPL-3.0-or-later
//! The tray icons ready to draw: one entry per visible item, in registration
//! order. An item's picture is decoded once and kept until what it was made
//! from (icon name, theme path or pixmap) changes.

const std = @import("std");
const tray_state = @import("tray_state.zig");
const tray_icon = @import("tray_icon.zig");
const icon_lookup = @import("icon_lookup.zig");

const TrayIcon = tray_icon.TrayIcon;

/// Drawn in the fallback circle when an item has no usable name either.
const unknown_letter = '?';

/// One visible item as the bar draws it.
pub const Entry = struct {
    /// Where the item lives, for clicks. Owned.
    service: []u8,
    path: []u8,
    /// Null when no picture could be made; the bar then draws `letter`.
    icon: ?TrayIcon,
    /// Upper-case first letter of the item's id or title.
    letter: u8,
    /// Hash of what `icon` was made from, to know when to remake it.
    source_key: u64,

    fn deinit(self: *Entry, allocator: std.mem.Allocator) void {
        allocator.free(self.service);
        allocator.free(self.path);
        if (self.icon) |*icon| icon.deinit(allocator);
    }
};

/// The entries of all visible items. Free with `deinit`.
pub const IconCache = struct {
    allocator: std.mem.Allocator,
    entries: std.ArrayList(Entry) = .empty,

    /// Makes an empty cache.
    pub fn init(allocator: std.mem.Allocator) IconCache {
        return .{ .allocator = allocator };
    }

    /// Frees every entry and its picture.
    pub fn deinit(self: *IconCache) void {
        freeEntries(self.allocator, &self.entries);
    }

    /// Drops every picture, so the next `refresh` loads them all again (for
    /// example after the icon theme changed).
    pub fn clear(self: *IconCache) void {
        freeEntries(self.allocator, &self.entries);
        self.entries = .empty;
    }

    /// Rebuilds the entries from `state`, reusing every picture whose source
    /// did not change. Pictures are `size` pixels square.
    pub fn refresh(
        self: *IconCache,
        io: std.Io,
        paths: icon_lookup.SearchPaths,
        state: *const tray_state.TrayState,
        size: u32,
    ) !void {
        var fresh: std.ArrayList(Entry) = .empty;
        errdefer freeEntries(self.allocator, &fresh);
        for (state.items.items) |item| {
            if (!item.isVisible()) continue;
            try fresh.ensureUnusedCapacity(self.allocator, 1);
            fresh.appendAssumeCapacity(try self.makeEntry(io, paths, item, size));
        }
        freeEntries(self.allocator, &self.entries);
        self.entries = fresh;
    }

    // Builds the entry for `item`, taking the old picture when it still fits.
    fn makeEntry(self: *IconCache, io: std.Io, paths: icon_lookup.SearchPaths, item: tray_state.Item, size: u32) !Entry {
        const service = try self.allocator.dupe(u8, item.service);
        errdefer self.allocator.free(service);
        const path = try self.allocator.dupe(u8, item.path);
        errdefer self.allocator.free(path);
        const key = sourceKey(item);
        const icon = self.takeIcon(item, key) orelse try tray_icon.load(self.allocator, io, paths, item, size);
        return .{ .service = service, .path = path, .icon = icon, .letter = letterFor(item), .source_key = key };
    }

    // Moves the old entry's picture out when the item and its source match.
    fn takeIcon(self: *IconCache, item: tray_state.Item, key: u64) ?TrayIcon {
        for (self.entries.items) |*entry| {
            if (entry.source_key != key) continue;
            if (!std.mem.eql(u8, entry.service, item.service) or !std.mem.eql(u8, entry.path, item.path)) continue;
            const icon = entry.icon orelse return null;
            entry.icon = null;
            return icon;
        }
        return null;
    }
};

fn freeEntries(allocator: std.mem.Allocator, entries: *std.ArrayList(Entry)) void {
    for (entries.items) |*entry| entry.deinit(allocator);
    entries.deinit(allocator);
}

// Hashes everything the picture is made from.
fn sourceKey(item: tray_state.Item) u64 {
    var hasher = std.hash.Wyhash.init(0);
    hasher.update(item.currentIconName());
    hasher.update(&.{0});
    hasher.update(item.properties.icon_theme_path);
    if (item.currentPixmap()) |pixmap| {
        hasher.update(std.mem.asBytes(&pixmap.width));
        hasher.update(std.mem.asBytes(&pixmap.height));
        hasher.update(pixmap.argb_bytes);
    }
    return hasher.final();
}

/// The letter the fallback icon shows: the first letter or digit of the id,
/// else of the title, upper-cased.
pub fn letterFor(item: tray_state.Item) u8 {
    for ([_][]const u8{ item.properties.id, item.properties.title }) |text| {
        if (text.len > 0 and std.ascii.isAlphanumeric(text[0])) return std.ascii.toUpper(text[0]);
    }
    return unknown_letter;
}

const testing = std.testing;
const test_size = 4;

fn addTestItem(state: *tray_state.TrayState, service: []const u8, colour_byte: u8) !void {
    _ = try state.add(service, "/StatusNotifierItem");
    const properties = try testProperties(colour_byte);
    // From here the state owns the properties, also when it fails.
    _ = try state.applyProperties(service, "/StatusNotifierItem", service, properties);
}

// An item called "app" with a one-pixel pixmap of red `colour_byte`.
fn testProperties(colour_byte: u8) !tray_state.ItemProperties {
    const id = try testing.allocator.dupe(u8, "app");
    errdefer testing.allocator.free(id);
    const bytes = try testing.allocator.alloc(u8, tray_state.pixmap_bytes_per_pixel);
    bytes[0..4].* = .{ 0xff, colour_byte, 0, 0 };
    return .{ .id = id, .icon_pixmap = .{ .width = 1, .height = 1, .argb_bytes = bytes } };
}

test "visible items get entries with their pictures" {
    var state = tray_state.TrayState.init(testing.allocator);
    defer state.deinit();
    try addTestItem(&state, ":1.5", 0x80);
    var paths = try icon_lookup.SearchPaths.init(testing.allocator, "hicolor", "/nonexistent", null);
    defer paths.deinit();
    var cache = IconCache.init(testing.allocator);
    defer cache.deinit();

    try cache.refresh(testing.io, paths, &state, test_size);
    try testing.expectEqual(@as(usize, 1), cache.entries.items.len);
    const entry = cache.entries.items[0];
    try testing.expectEqualStrings(":1.5", entry.service);
    try testing.expectEqual(@as(u8, 'A'), entry.letter);
    try testing.expectEqual(@as(u8, 0x80), entry.icon.?.rgba[0]);
}

test "an unchanged item keeps its picture" {
    var state = tray_state.TrayState.init(testing.allocator);
    defer state.deinit();
    try addTestItem(&state, ":1.5", 0x80);
    var paths = try icon_lookup.SearchPaths.init(testing.allocator, "hicolor", "/nonexistent", null);
    defer paths.deinit();
    var cache = IconCache.init(testing.allocator);
    defer cache.deinit();

    try cache.refresh(testing.io, paths, &state, test_size);
    const first_pixels = cache.entries.items[0].icon.?.rgba.ptr;
    try cache.refresh(testing.io, paths, &state, test_size);
    try testing.expectEqual(first_pixels, cache.entries.items[0].icon.?.rgba.ptr);
}

test "the fallback letter comes from the id, then the title" {
    var item: tray_state.Item = .{ .service = &.{}, .path = &.{}, .owner = &.{}, .loaded = true, .properties = .{} };
    try testing.expectEqual(@as(u8, unknown_letter), letterFor(item));
    var title = "nm-applet".*;
    item.properties.title = &title;
    try testing.expectEqual(@as(u8, 'N'), letterFor(item));
}
