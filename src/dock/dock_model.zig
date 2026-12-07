// SPDX-License-Identifier: GPL-3.0-or-later
//! What the dock shows, worked out from three plain lists: the pinned ids,
//! the known desktop apps and the open windows. Pinned apps come first in
//! their order, then running apps that are not pinned in first-seen order.
//! No Wayland and no files here, so the rules are easy to test.

const std = @import("std");
const app_match = @import("app_match.zig");
const click_cycle = @import("click_cycle.zig");

pub const WindowRef = click_cycle.WindowRef;

/// Most indicator dots drawn under one app, however many windows it has.
pub const max_indicators = 4;

/// A desktop app the model may name windows after.
pub const CatalogApp = struct {
    /// The desktop id without `.desktop`.
    id: []const u8,
    name: []const u8,
    icon: []const u8 = "",
    wm_class: []const u8 = "",
};

/// An open window as the model needs it.
pub const Window = struct {
    id: u32,
    app_id: []const u8,
    last_active: u64 = 0,
    activated: bool = false,
};

/// One icon of the dock.
pub const Item = struct {
    /// The desktop id when known or pinned, else the window's `app_id`.
    key: []const u8,
    /// The name for the tooltip and menu.
    name: []const u8,
    /// The icon name to look up; empty means the generic icon.
    icon: []const u8,
    pinned: bool,
    /// The app's windows in first-seen order.
    windows: []const WindowRef,
    /// True when one of the windows has focus.
    focused: bool,

    /// True when at least one window is open.
    pub fn isRunning(self: Item) bool {
        return self.windows.len > 0;
    }

    /// Indicator dots to draw: one per window up to `max_indicators`.
    pub fn indicatorCount(self: Item) usize {
        return @min(self.windows.len, max_indicators);
    }

    /// The window a left click should activate, or null when not running.
    pub fn clickTarget(self: Item) ?u32 {
        return click_cycle.nextWindow(self.windows);
    }
};

/// A rebuilt-on-change list of items. Owns its strings in an arena.
pub const DockModel = struct {
    arena: std.heap.ArenaAllocator,
    items: []const Item = &.{},

    /// An empty model. `allocator` must outlive it.
    pub fn init(allocator: std.mem.Allocator) DockModel {
        return .{ .arena = std.heap.ArenaAllocator.init(allocator) };
    }

    /// Frees the items.
    pub fn deinit(self: *DockModel) void {
        self.arena.deinit();
    }

    /// Works the items out again. On an error the old items stay.
    pub fn rebuild(
        self: *DockModel,
        allocator: std.mem.Allocator,
        pins: []const []const u8,
        catalog: []const CatalogApp,
        windows: []const Window,
    ) !void {
        var fresh = std.heap.ArenaAllocator.init(allocator);
        errdefer fresh.deinit();
        const items = try buildItems(fresh.allocator(), pins, catalog, windows);
        self.arena.deinit();
        self.arena = fresh;
        self.items = items;
    }

    /// The item with `key`, or null.
    pub fn find(self: *const DockModel, key: []const u8) ?Item {
        for (self.items) |item| {
            if (std.mem.eql(u8, item.key, key)) return item;
        }
        return null;
    }
};

// An item while windows are still being added to it.
const Draft = struct {
    key: []const u8,
    name: []const u8,
    icon: []const u8,
    wm_class: []const u8,
    pinned: bool,
    windows: std.ArrayList(WindowRef) = .empty,
};

fn buildItems(arena: std.mem.Allocator, pins: []const []const u8, catalog: []const CatalogApp, windows: []const Window) ![]const Item {
    var drafts: std.ArrayList(Draft) = .empty;
    for (pins) |id| try drafts.append(arena, try pinnedDraft(arena, id, catalog));
    for (windows) |window| {
        const draft = try draftFor(arena, &drafts, catalog, window.app_id);
        try draft.windows.append(arena, .{ .id = window.id, .last_active = window.last_active, .activated = window.activated });
    }
    const items = try arena.alloc(Item, drafts.items.len);
    for (drafts.items, items) |draft, *item| item.* = finish(draft);
    return items;
}

fn finish(draft: Draft) Item {
    var focused = false;
    for (draft.windows.items) |window| focused = focused or window.activated;
    return .{ .key = draft.key, .name = draft.name, .icon = draft.icon, .pinned = draft.pinned, .windows = draft.windows.items, .focused = focused };
}

fn pinnedDraft(arena: std.mem.Allocator, id: []const u8, catalog: []const CatalogApp) !Draft {
    const key = try arena.dupe(u8, id);
    const app = findById(catalog, id) orelse return .{ .key = key, .name = key, .icon = key, .wm_class = "", .pinned = true };
    return fromApp(arena, app, true);
}

fn fromApp(arena: std.mem.Allocator, app: CatalogApp, pinned: bool) !Draft {
    return .{
        .key = try arena.dupe(u8, app.id),
        .name = try arena.dupe(u8, app.name),
        .icon = try arena.dupe(u8, app.icon),
        .wm_class = try arena.dupe(u8, app.wm_class),
        .pinned = pinned,
    };
}

// The item a window with `app_id` belongs to, made when none fits yet.
// Exact ids are tried before the looser rules, so `firefox` and
// `org.mozilla.firefox` apps are not mixed up.
fn draftFor(arena: std.mem.Allocator, drafts: *std.ArrayList(Draft), catalog: []const CatalogApp, app_id: []const u8) !*Draft {
    if (findDraft(drafts.items, app_id, true)) |draft| return draft;
    if (findDraft(drafts.items, app_id, false)) |draft| return draft;
    const app = findById(catalog, app_id) orelse findLoose(catalog, app_id);
    if (app) |known| {
        // A loose catalog match may name an app already shown (a pin by id).
        if (findDraft(drafts.items, known.id, true)) |draft| return draft;
        try drafts.append(arena, try fromApp(arena, known, false));
    } else {
        const key = try arena.dupe(u8, app_id);
        try drafts.append(arena, .{ .key = key, .name = key, .icon = "", .wm_class = "", .pinned = false });
    }
    return &drafts.items[drafts.items.len - 1];
}

fn findDraft(drafts: []Draft, app_id: []const u8, exact: bool) ?*Draft {
    for (drafts) |*draft| {
        if (std.mem.eql(u8, draft.key, app_id)) return draft;
        if (exact) continue;
        if (app_match.matches(app_id, .{ .id = draft.key, .wm_class = draft.wm_class })) return draft;
    }
    return null;
}

fn findById(catalog: []const CatalogApp, id: []const u8) ?CatalogApp {
    for (catalog) |app| {
        if (std.mem.eql(u8, app.id, id)) return app;
    }
    return null;
}

fn findLoose(catalog: []const CatalogApp, app_id: []const u8) ?CatalogApp {
    for (catalog) |app| {
        if (app_match.matches(app_id, .{ .id = app.id, .wm_class = app.wm_class })) return app;
    }
    return null;
}

const testing = std.testing;

const test_catalog = [_]CatalogApp{
    .{ .id = "foot", .name = "Foot", .icon = "foot" },
    .{ .id = "org.mozilla.firefox", .name = "Firefox", .icon = "firefox", .wm_class = "firefox-esr" },
};

test "pinned apps show without windows, in order" {
    var model = DockModel.init(testing.allocator);
    defer model.deinit();
    try model.rebuild(testing.allocator, &.{ "org.mozilla.firefox", "foot" }, &test_catalog, &.{});
    try testing.expectEqual(@as(usize, 2), model.items.len);
    try testing.expectEqualStrings("Firefox", model.items[0].name);
    try testing.expect(model.items[0].pinned and !model.items[0].isRunning());
    try testing.expectEqualStrings("foot", model.items[1].key);
}

test "a window joins its pinned app and counts as running" {
    var model = DockModel.init(testing.allocator);
    defer model.deinit();
    const windows = [_]Window{ .{ .id = 1, .app_id = "firefox" }, .{ .id = 2, .app_id = "firefox-esr", .activated = true } };
    try model.rebuild(testing.allocator, &.{"org.mozilla.firefox"}, &test_catalog, &windows);
    try testing.expectEqual(@as(usize, 1), model.items.len);
    try testing.expectEqual(@as(usize, 2), model.items[0].windows.len);
    try testing.expect(model.items[0].focused);
    try testing.expectEqual(@as(usize, 2), model.items[0].indicatorCount());
}

test "running apps that are not pinned follow the pinned ones in first-seen order" {
    var model = DockModel.init(testing.allocator);
    defer model.deinit();
    const windows = [_]Window{ .{ .id = 1, .app_id = "mystery" }, .{ .id = 2, .app_id = "foot" }, .{ .id = 3, .app_id = "mystery" } };
    try model.rebuild(testing.allocator, &.{"firefox-missing"}, &test_catalog, &windows);
    try testing.expectEqual(@as(usize, 3), model.items.len);
    try testing.expectEqualStrings("firefox-missing", model.items[0].key);
    try testing.expectEqualStrings("mystery", model.items[1].key);
    try testing.expectEqual(@as(usize, 2), model.items[1].windows.len);
    try testing.expectEqualStrings("", model.items[1].icon);
    try testing.expectEqualStrings("Foot", model.items[2].name);
    try testing.expect(!model.items[2].pinned);
}

test "indicators stop at the maximum" {
    var model = DockModel.init(testing.allocator);
    defer model.deinit();
    var windows: [7]Window = undefined;
    for (&windows, 0..) |*window, index| window.* = .{ .id = @intCast(index), .app_id = "foot" };
    try model.rebuild(testing.allocator, &.{}, &test_catalog, &windows);
    try testing.expectEqual(@as(usize, 7), model.items[0].windows.len);
    try testing.expectEqual(@as(usize, max_indicators), model.items[0].indicatorCount());
}

test "only the item with the focused window is focused" {
    var model = DockModel.init(testing.allocator);
    defer model.deinit();
    const windows = [_]Window{ .{ .id = 1, .app_id = "foot" }, .{ .id = 2, .app_id = "other", .activated = true } };
    try model.rebuild(testing.allocator, &.{}, &test_catalog, &windows);
    try testing.expect(!model.find("foot").?.focused);
    try testing.expect(model.find("other").?.focused);
}

test "the click target is the most recent window, then the next one" {
    var model = DockModel.init(testing.allocator);
    defer model.deinit();
    const windows = [_]Window{ .{ .id = 1, .app_id = "foot", .last_active = 1 }, .{ .id = 2, .app_id = "foot", .last_active = 4 } };
    try model.rebuild(testing.allocator, &.{}, &test_catalog, &windows);
    try testing.expectEqual(@as(?u32, 2), model.items[0].clickTarget());
    try testing.expectEqual(@as(?u32, null), (Item{ .key = "x", .name = "x", .icon = "", .pinned = true, .windows = &.{}, .focused = false }).clickTarget());
}

test "windows without an app id share one item" {
    var model = DockModel.init(testing.allocator);
    defer model.deinit();
    const windows = [_]Window{ .{ .id = 1, .app_id = "" }, .{ .id = 2, .app_id = "" } };
    try model.rebuild(testing.allocator, &.{}, &test_catalog, &windows);
    try testing.expectEqual(@as(usize, 1), model.items.len);
}
