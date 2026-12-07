// SPDX-License-Identifier: GPL-3.0-or-later
//! Mango's list of windows (its "clients"), as `get all-clients` reports it:
//! `{"clients":[{"id":3,"title":..,"appid":..,"monitor":..,"tags":[1],
//! "x":..,"y":..,"width":..,"height":..,"is_floating":..,...}]}`.
//! Parsing is pure: one JSON line in, a fixed-capacity `ClientList` out, so
//! the list owns no heap memory.

const std = @import("std");
const mango_state = @import("mango_state.zig");

/// Windows kept from one list; more are counted in `dropped_count`.
pub const max_clients = 64;
/// Longest app id kept; longer ones are cut.
pub const app_id_capacity = 128;

pub const AppId = mango_state.FixedText(app_id_capacity);
const Title = mango_state.Title;
const MonitorName = mango_state.MonitorName;
const max_tags = mango_state.max_tags;
const pixels = mango_state.pixelsFromJson;

/// Where a window sits, in Mango's global layout coordinates.
pub const Geometry = struct {
    x: i32 = 0,
    y: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,
};

/// One window.
pub const Client = struct {
    id: u32 = 0,
    title: Title = .{},
    app_id: AppId = .{},
    monitor: MonitorName = .{},
    /// Bit `n - 1` set when the window is on tag `n` (1-9).
    tag_mask: u16 = 0,
    geometry: Geometry = .{},
    floating: bool = false,
    focused: bool = false,
    urgent: bool = false,
    minimized: bool = false,
    fullscreen: bool = false,

    /// Whether the window is on 1-based tag `tag_number`.
    pub fn isOnTag(client: *const Client, tag_number: u8) bool {
        if (tag_number < 1 or tag_number > max_tags) return false;
        return client.tag_mask & tagBit(tag_number) != 0;
    }
};

/// What `ClientList.applyLine` did.
pub const ApplyResult = enum {
    /// The line was not a client list (an error object or bad JSON).
    ignored,
    /// The list now holds the line's windows.
    replaced,
};

// Only the keys the shell uses; the rest are ignored. Mango leaves a string
// key out when its value is unknown, so every field has a default.
const ClientJson = struct {
    id: i64 = 0,
    title: ?[]const u8 = null,
    appid: ?[]const u8 = null,
    monitor: ?[]const u8 = null,
    tags: []const i64 = &.{},
    // Numbers, not integers, so a fractional value cannot drop the list.
    x: f64 = 0,
    y: f64 = 0,
    width: f64 = 0,
    height: f64 = 0,
    is_floating: bool = false,
    is_focused: bool = false,
    is_urgent: bool = false,
    is_minimized: bool = false,
    is_fullscreen: bool = false,
};

const LineJson = struct {
    clients: ?[]const ClientJson = null,
};

/// The windows from the last client list line.
pub const ClientList = struct {
    clients: [max_clients]Client = @splat(.{}),
    count: usize = 0,
    /// Windows left out because the list was full.
    dropped_count: usize = 0,

    /// The windows, in Mango's order.
    pub fn slice(self: *const ClientList) []const Client {
        return self.clients[0..self.count];
    }

    /// How many windows are on 1-based tag `tag_number`.
    pub fn countOnTag(self: *const ClientList, tag_number: u8) usize {
        var total: usize = 0;
        for (self.slice()) |*client| {
            if (client.isOnTag(tag_number)) total += 1;
        }
        return total;
    }

    /// The window with id `id`, or null.
    pub fn find(self: *const ClientList, id: u32) ?*const Client {
        for (self.slice()) |*client| {
            if (client.id == id) return client;
        }
        return null;
    }

    /// Replaces the list with the windows in one JSON line. `allocator` is
    /// only scratch space for parsing; everything is freed before returning.
    /// Anything that is not a client list leaves the list as it was.
    pub fn applyLine(self: *ClientList, allocator: std.mem.Allocator, line: []const u8) !ApplyResult {
        const parsed = std.json.parseFromSlice(LineJson, allocator, line, .{
            .ignore_unknown_fields = true,
        }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            // An error object or broken JSON is not a list; keep the old one.
            else => return .ignored,
        };
        defer parsed.deinit();
        const clients = parsed.value.clients orelse return .ignored;
        self.count = 0;
        self.dropped_count = 0;
        for (clients) |json| self.add(json);
        return .replaced;
    }

    fn add(self: *ClientList, json: ClientJson) void {
        // Ids are positive; anything else cannot be focused by id.
        if (json.id <= 0 or json.id > std.math.maxInt(u32)) return;
        if (self.count == max_clients) {
            self.dropped_count += 1;
            return;
        }
        self.clients[self.count] = clientFromJson(json);
        self.count += 1;
    }
};

fn clientFromJson(json: ClientJson) Client {
    return .{
        .id = @intCast(json.id),
        .title = Title.of(json.title orelse ""),
        .app_id = AppId.of(json.appid orelse ""),
        .monitor = MonitorName.of(json.monitor orelse ""),
        .tag_mask = tagMask(json.tags),
        .geometry = .{
            .x = pixels(json.x),
            .y = pixels(json.y),
            .width = pixels(json.width),
            .height = pixels(json.height),
        },
        .floating = json.is_floating,
        .focused = json.is_focused,
        .urgent = json.is_urgent,
        .minimized = json.is_minimized,
        .fullscreen = json.is_fullscreen,
    };
}

// Mango lists tags as 1-based numbers, with 0 for its hidden tag; only 1-9
// are shown, so the rest are dropped.
fn tagMask(tags: []const i64) u16 {
    var mask: u16 = 0;
    for (tags) |tag| {
        if (tag < 1 or tag > max_tags) continue;
        mask |= tagBit(@intCast(tag));
    }
    return mask;
}

fn tagBit(tag_number: u8) u16 {
    return @as(u16, 1) << @intCast(tag_number - 1);
}

// A line shaped like Mango 0.19.7's `get all-clients` reply (all keys, in
// Mango's order), with three windows over tags 1, 2 and 5.
const three_clients =
    \\{"clients":[{"id":3,"pid":1201,"foreign_toplevel_id":"0x3","title":"~/src","appid":"foot","monitor":"DP-1","tags":[1],"is_xwayland":false,"is_swallowing":false,"is_swallowedby":false,"is_group":false,"is_group_focus":false,"is_visible":true,"is_focused":true,"is_fullscreen":false,"is_floating":false,"is_maximized":false,"is_global":false,"is_unglobal":false,"is_overlay":false,"is_fakefullscreen":false,"is_minimized":false,"is_urgent":false,"is_scratchpad":false,"is_namedscratchpad":false,"x":10,"y":42,"width":945,"height":1028,"scroller_proportion":0.8},
    \\{"id":5,"pid":1300,"foreign_toplevel_id":"0x5","title":"Mozilla Firefox","appid":"firefox","monitor":"DP-1","tags":[2,5],"is_xwayland":false,"is_swallowing":false,"is_swallowedby":false,"is_group":false,"is_group_focus":false,"is_visible":false,"is_focused":false,"is_fullscreen":false,"is_floating":true,"is_maximized":false,"is_global":false,"is_unglobal":false,"is_overlay":false,"is_fakefullscreen":false,"is_minimized":false,"is_urgent":true,"is_scratchpad":false,"is_namedscratchpad":false,"x":300,"y":200,"width":800,"height":600,"scroller_proportion":0.8},
    \\{"id":9,"pid":1402,"foreign_toplevel_id":"0x9","title":"notes","appid":"org.gnome.TextEditor","monitor":"HDMI-A-1","tags":[0,1,12],"is_xwayland":false,"is_swallowing":false,"is_swallowedby":false,"is_group":false,"is_group_focus":false,"is_visible":true,"is_focused":false,"is_fullscreen":false,"is_floating":false,"is_maximized":false,"is_global":false,"is_unglobal":false,"is_overlay":false,"is_fakefullscreen":false,"is_minimized":true,"is_urgent":false,"is_scratchpad":false,"is_namedscratchpad":false,"x":1920,"y":0,"width":1280,"height":1024,"scroller_proportion":1.0}]}
;

test "a Mango client list gives each window's fields" {
    var list = ClientList{};
    try std.testing.expectEqual(.replaced, try list.applyLine(std.testing.allocator, three_clients));
    try std.testing.expectEqual(3, list.count);

    const term = list.slice()[0];
    try std.testing.expectEqual(3, term.id);
    try std.testing.expectEqualStrings("~/src", term.title.slice());
    try std.testing.expectEqualStrings("foot", term.app_id.slice());
    try std.testing.expectEqualStrings("DP-1", term.monitor.slice());
    try std.testing.expectEqual(Geometry{ .x = 10, .y = 42, .width = 945, .height = 1028 }, term.geometry);
    try std.testing.expect(term.focused and !term.floating);

    const browser = list.find(5).?;
    try std.testing.expect(browser.floating and browser.urgent);
    try std.testing.expect(list.slice()[2].minimized);
}

test "tags become a mask of 1-9 and others are dropped" {
    var list = ClientList{};
    _ = try list.applyLine(std.testing.allocator, three_clients);
    const browser = list.find(5).?;
    try std.testing.expect(browser.isOnTag(2) and browser.isOnTag(5));
    try std.testing.expect(!browser.isOnTag(1));
    // Tag 0 (Mango's hidden tag) and tag 12 are not shown.
    try std.testing.expectEqual(0b1, list.find(9).?.tag_mask);
    try std.testing.expectEqual(2, list.countOnTag(1));
    try std.testing.expectEqual(1, list.countOnTag(5));
    try std.testing.expectEqual(0, list.countOnTag(9));
    try std.testing.expect(!browser.isOnTag(0) and !browser.isOnTag(10));
}

test "an empty list empties it and an error keeps the old one" {
    var list = ClientList{};
    _ = try list.applyLine(std.testing.allocator, three_clients);
    try std.testing.expectEqual(.ignored, try list.applyLine(std.testing.allocator, "{\"error\":\"unknown command\"}"));
    try std.testing.expectEqual(.ignored, try list.applyLine(std.testing.allocator, "not json"));
    try std.testing.expectEqual(3, list.count);
    try std.testing.expectEqual(.replaced, try list.applyLine(std.testing.allocator, "{\"clients\":[]}"));
    try std.testing.expectEqual(0, list.count);
}

test "missing strings and bad ids are tolerated" {
    var list = ClientList{};
    const line =
        \\{"clients":[{"id":4,"tags":[3]},{"id":0,"title":"no id"},{"id":-2}]}
    ;
    _ = try list.applyLine(std.testing.allocator, line);
    try std.testing.expectEqual(1, list.count);
    try std.testing.expectEqualStrings("", list.slice()[0].title.slice());
    try std.testing.expectEqualStrings("", list.slice()[0].app_id.slice());
    try std.testing.expect(list.slice()[0].isOnTag(3));
}

test "windows beyond the capacity are counted, not kept" {
    var line: std.ArrayList(u8) = .empty;
    defer line.deinit(std.testing.allocator);
    try line.appendSlice(std.testing.allocator, "{\"clients\":[");
    const listed = max_clients + 2;
    for (0..listed) |index| {
        if (index > 0) try line.append(std.testing.allocator, ',');
        try line.print(std.testing.allocator, "{{\"id\":{d},\"tags\":[1]}}", .{index + 1});
    }
    try line.appendSlice(std.testing.allocator, "]}");

    var list = ClientList{};
    _ = try list.applyLine(std.testing.allocator, line.items);
    try std.testing.expectEqual(max_clients, list.count);
    try std.testing.expectEqual(2, list.dropped_count);
}
