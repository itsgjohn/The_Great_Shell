// SPDX-License-Identifier: GPL-3.0-or-later
//! What the shell knows about Mango: its monitors, which one is focused, the
//! tags 1-9 of each and the focused window title. `applyLine` feeds it one
//! JSON line from Mango's IPC. The state owns no heap memory, so the bar can
//! copy it freely.

const std = @import("std");

/// The bar shows tags 1-9; higher tags are ignored.
pub const max_tags = 9;
/// Most monitors tracked; further ones are ignored.
pub const max_monitors = 8;
/// Capacities of the fixed text fields, in bytes.
pub const monitor_name_capacity = 64;
pub const layout_symbol_capacity = 16;
pub const title_capacity = 256;

const utf8_continuation_mask = 0xC0;
const utf8_continuation_bits = 0x80;

/// Text in a fixed buffer. Text longer than the capacity is cut at a UTF-8
/// boundary. Unused bytes are always zero, so equal texts compare equal.
pub fn FixedText(comptime capacity: usize) type {
    return struct {
        const Self = @This();

        bytes: [capacity]u8 = @splat(0),
        len: usize = 0,

        /// Builds a text from `text`, cutting it when it is too long.
        pub fn of(text: []const u8) Self {
            var result = Self{};
            var end = @min(text.len, capacity);
            // Do not end in the middle of a multi-byte character.
            while (end > 0 and end < text.len and isContinuation(text[end])) end -= 1;
            @memcpy(result.bytes[0..end], text[0..end]);
            result.len = end;
            return result;
        }

        /// The text.
        pub fn slice(self: *const Self) []const u8 {
            return self.bytes[0..self.len];
        }

        fn isContinuation(byte: u8) bool {
            return (byte & utf8_continuation_mask) == utf8_continuation_bits;
        }
    };
}

pub const MonitorName = FixedText(monitor_name_capacity);
pub const LayoutSymbol = FixedText(layout_symbol_capacity);
pub const Title = FixedText(title_capacity);

/// One tag of one monitor.
pub const Tag = struct {
    active: bool = false,
    occupied: bool = false,
    urgent: bool = false,
};

/// One monitor as Mango reports it.
pub const Monitor = struct {
    name: MonitorName = .{},
    focused: bool = false,
    layout_symbol: LayoutSymbol = .{},
    title: Title = .{},
    tags: [max_tags]Tag = @splat(.{}),
    /// Area in Mango's global layout coordinates; windows' positions in the
    /// client list are in the same space.
    x: i32 = 0,
    y: i32 = 0,
    width: i32 = 0,
    height: i32 = 0,
};

/// What `applyLine` did.
pub const Change = enum {
    /// The line was not a state line (or not valid JSON).
    ignored,
    /// A state line that changed nothing visible.
    unchanged,
    /// The state differs from before; the bar should redraw.
    changed,
};

const ClientJson = struct {
    title: ?[]const u8 = null,
};

const MonitorJson = struct {
    name: ?[]const u8 = null,
    active: bool = false,
    layout_symbol: ?[]const u8 = null,
    active_client: ?ClientJson = null,
    // Numbers, not integers, so a fractional value cannot make the whole
    // line (and so the bar's tags) fail to parse.
    x: f64 = 0,
    y: f64 = 0,
    width: f64 = 0,
    height: f64 = 0,
};

const TagJson = struct {
    index: i64 = 0,
    is_active: bool = false,
    is_urgent: bool = false,
    client_count: i64 = 0,
};

const MonitorTagsJson = struct {
    monitor: ?[]const u8 = null,
    tags: []const TagJson = &.{},
};

// One struct for both line kinds: unknown keys are ignored, so whichever key
// is present decides what the line is.
const LineJson = struct {
    monitors: ?[]const MonitorJson = null,
    all_tags: ?[]const MonitorTagsJson = null,
};

/// Turns a JSON number into whole pixels, clamped so any value fits.
pub fn pixelsFromJson(value: f64) i32 {
    if (std.math.isNan(value)) return 0;
    const clamped = std.math.clamp(@round(value), std.math.minInt(i32), std.math.maxInt(i32));
    return @intFromFloat(clamped);
}

/// The Mango state, updated line by line.
pub const MangoState = struct {
    monitors: [max_monitors]Monitor = @splat(.{}),
    monitor_count: usize = 0,

    /// The monitors that are known.
    pub fn monitorSlice(self: *const MangoState) []const Monitor {
        return self.monitors[0..self.monitor_count];
    }

    /// The focused monitor, or null when none is known to be focused.
    pub fn focusedMonitor(self: *const MangoState) ?*const Monitor {
        for (self.monitorSlice()) |*monitor| {
            if (monitor.focused) return monitor;
        }
        return null;
    }

    /// Parses one JSON line and updates the state. `allocator` is only
    /// scratch space for parsing; everything is freed before returning.
    pub fn applyLine(self: *MangoState, allocator: std.mem.Allocator, line: []const u8) !Change {
        const parsed = std.json.parseFromSlice(LineJson, allocator, line, .{
            .ignore_unknown_fields = true,
        }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            // Bad JSON or a wrong shape (such as an error object) is not
            // state; skipping it keeps the last good state.
            else => return .ignored,
        };
        defer parsed.deinit();
        if (parsed.value.monitors) |monitors| return self.applyMonitors(monitors);
        if (parsed.value.all_tags) |all_tags| return self.applyAllTags(all_tags);
        return .ignored;
    }

    fn applyMonitors(self: *MangoState, monitors: []const MonitorJson) Change {
        var next = MangoState{};
        for (monitors) |json| {
            const name_text = json.name orelse continue;
            if (next.monitor_count == max_monitors) break;
            const name = MonitorName.of(name_text);
            var monitor = self.findMonitor(name.slice()) orelse Monitor{ .name = name };
            monitor.focused = json.active;
            monitor.layout_symbol = LayoutSymbol.of(json.layout_symbol orelse "");
            const client_title = if (json.active_client) |client| client.title else null;
            monitor.title = Title.of(client_title orelse "");
            monitor.x = pixelsFromJson(json.x);
            monitor.y = pixelsFromJson(json.y);
            monitor.width = pixelsFromJson(json.width);
            monitor.height = pixelsFromJson(json.height);
            next.monitors[next.monitor_count] = monitor;
            next.monitor_count += 1;
        }
        return self.replaceWith(next);
    }

    fn applyAllTags(self: *MangoState, all_tags: []const MonitorTagsJson) Change {
        var next = self.*;
        for (all_tags) |entry| {
            const name_text = entry.monitor orelse continue;
            const monitor = next.findOrAddMonitor(name_text) orelse continue;
            for (entry.tags) |tag| applyTag(monitor, tag);
        }
        return self.replaceWith(next);
    }

    fn applyTag(monitor: *Monitor, tag: TagJson) void {
        if (tag.index < 1 or tag.index > max_tags) return;
        const slot: usize = @intCast(tag.index - 1);
        monitor.tags[slot] = .{
            .active = tag.is_active,
            .occupied = tag.client_count > 0,
            .urgent = tag.is_urgent,
        };
    }

    fn findMonitor(self: *const MangoState, name: []const u8) ?Monitor {
        for (self.monitorSlice()) |monitor| {
            if (std.mem.eql(u8, monitor.name.slice(), name)) return monitor;
        }
        return null;
    }

    fn findOrAddMonitor(self: *MangoState, name_text: []const u8) ?*Monitor {
        const name = MonitorName.of(name_text);
        for (self.monitors[0..self.monitor_count]) |*monitor| {
            if (std.mem.eql(u8, monitor.name.slice(), name.slice())) return monitor;
        }
        if (self.monitor_count == max_monitors) return null;
        const added = &self.monitors[self.monitor_count];
        added.* = Monitor{ .name = name };
        self.monitor_count += 1;
        return added;
    }

    fn replaceWith(self: *MangoState, next: MangoState) Change {
        if (self.sameAs(next)) return .unchanged;
        self.* = next;
        return .changed;
    }

    fn sameAs(self: *const MangoState, other: MangoState) bool {
        if (self.monitor_count != other.monitor_count) return false;
        for (self.monitorSlice(), other.monitorSlice()) |mine, theirs| {
            if (!std.meta.eql(mine, theirs)) return false;
        }
        return true;
    }
};

const two_monitors =
    \\{"monitors":[{"name":"DP-1","active":true,"layout_symbol":"T","tag_num":9,"active_tags":[1],"x":0,"y":0,"width":1920,"height":1080,"active_client":{"id":1,"title":"term","appid":"foot"}},
    \\{"name":"HDMI-A-1","active":false,"layout_symbol":"S","active_client":{"id":null,"title":null,"appid":null}}]}
;

test "a monitors line gives two monitors, one focused" {
    var state = MangoState{};
    const change = try state.applyLine(std.testing.allocator, two_monitors);
    try std.testing.expectEqual(Change.changed, change);
    try std.testing.expectEqual(@as(usize, 2), state.monitor_count);
    const focused = state.focusedMonitor().?;
    try std.testing.expectEqualStrings("DP-1", focused.name.slice());
    try std.testing.expectEqualStrings("term", focused.title.slice());
    try std.testing.expectEqualStrings("T", focused.layout_symbol.slice());
    try std.testing.expectEqual(1920, focused.width);
    try std.testing.expectEqual(1080, focused.height);
    try std.testing.expectEqualStrings("", state.monitors[1].title.slice());
}

test "an all_tags line marks occupied and urgent tags" {
    var state = MangoState{};
    _ = try state.applyLine(std.testing.allocator, two_monitors);
    const line =
        \\{"all_tags":[{"monitor":"DP-1","tags":[{"index":1,"is_active":true,"is_urgent":false,"layout":"T","client_count":0},
        \\{"index":2,"is_active":false,"is_urgent":false,"client_count":2},{"index":3,"is_active":false,"is_urgent":true,"client_count":1},
        \\{"index":12,"is_active":true,"is_urgent":true,"client_count":5}],"active_tags":[1]}]}
    ;
    try std.testing.expectEqual(Change.changed, try state.applyLine(std.testing.allocator, line));
    const tags = state.monitors[0].tags;
    try std.testing.expect(tags[0].active and !tags[0].occupied);
    try std.testing.expect(tags[1].occupied and !tags[1].urgent);
    try std.testing.expect(tags[2].urgent);
    // Tag 12 is outside 1-9 and must not land on any slot.
    try std.testing.expect(!tags[8].active and !tags[8].urgent);
}

test "an all_tags entry for an unknown monitor adds it" {
    var state = MangoState{};
    const line =
        \\{"all_tags":[{"monitor":"eDP-1","tags":[{"index":4,"is_active":true,"client_count":1}]}]}
    ;
    try std.testing.expectEqual(Change.changed, try state.applyLine(std.testing.allocator, line));
    try std.testing.expectEqual(@as(usize, 1), state.monitor_count);
    try std.testing.expect(state.monitors[0].tags[3].active);
}

test "the same line twice reports no change the second time" {
    var state = MangoState{};
    _ = try state.applyLine(std.testing.allocator, two_monitors);
    try std.testing.expectEqual(Change.unchanged, try state.applyLine(std.testing.allocator, two_monitors));
}

test "error objects and garbage are ignored" {
    var state = MangoState{};
    _ = try state.applyLine(std.testing.allocator, two_monitors);
    try std.testing.expectEqual(Change.ignored, try state.applyLine(std.testing.allocator, "{\"error\":\"x\"}"));
    try std.testing.expectEqual(Change.ignored, try state.applyLine(std.testing.allocator, "not json"));
    try std.testing.expectEqual(@as(usize, 2), state.monitor_count);
}

test "a long title is cut at a character boundary" {
    var state = MangoState{};
    var text: [300]u8 = @splat('a');
    // A two-byte character straddles the cut: its first byte is the last
    // one that fits, so the whole character must go.
    text[title_capacity - 1] = 0xC3;
    text[title_capacity] = 0xA9;
    var big: [600]u8 = undefined;
    const json = try std.fmt.bufPrint(&big, "{{\"monitors\":[{{\"name\":\"M\",\"active_client\":{{\"title\":\"{s}\"}}}}]}}", .{text[0..]});
    _ = try state.applyLine(std.testing.allocator, json);
    const title = state.monitors[0].title.slice();
    try std.testing.expectEqual(@as(usize, title_capacity - 1), title.len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(title));
}

test "a monitor missing from a monitors line is removed" {
    var state = MangoState{};
    _ = try state.applyLine(std.testing.allocator, two_monitors);
    const one = "{\"monitors\":[{\"name\":\"DP-1\",\"active\":true}]}";
    try std.testing.expectEqual(Change.changed, try state.applyLine(std.testing.allocator, one));
    try std.testing.expectEqual(@as(usize, 1), state.monitor_count);
}

test "a null title becomes empty and tags survive a monitors line" {
    var state = MangoState{};
    const tags_line = "{\"all_tags\":[{\"monitor\":\"DP-1\",\"tags\":[{\"index\":2,\"client_count\":1}]}]}";
    _ = try state.applyLine(std.testing.allocator, tags_line);
    _ = try state.applyLine(std.testing.allocator, two_monitors);
    try std.testing.expect(state.monitors[0].tags[1].occupied);
    const null_title = "{\"monitors\":[{\"name\":\"DP-1\",\"active\":true,\"active_client\":{\"title\":null}}]}";
    _ = try state.applyLine(std.testing.allocator, null_title);
    try std.testing.expectEqualStrings("", state.monitors[0].title.slice());
}

test "pixels from JSON are rounded and clamped" {
    try std.testing.expectEqual(1920, pixelsFromJson(1920));
    try std.testing.expectEqual(3, pixelsFromJson(2.6));
    try std.testing.expectEqual(std.math.maxInt(i32), pixelsFromJson(1e12));
    try std.testing.expectEqual(0, pixelsFromJson(std.math.nan(f64)));
}
