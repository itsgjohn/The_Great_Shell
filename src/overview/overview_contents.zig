// SPDX-License-Identifier: GPL-3.0-or-later
//! What the overview shows, sorted into its nine tag cells: the windows of
//! one monitor (from Mango's client list) grouped by tag, plus which tags are
//! active or urgent and the monitor's area, which scales window positions
//! into a cell. Pure: built from parsed Mango data, no I/O.

const std = @import("std");
const mango_state = @import("../mango/mango_state.zig");
const mango_clients = @import("../mango/mango_clients.zig");

const ClientList = mango_clients.ClientList;
pub const Geometry = mango_clients.Geometry;

/// One cell per tag, tags 1-9.
pub const tag_count = mango_state.max_tags;

/// The windows of one tag, as indexes into the client list, in Mango's order.
pub const CellWindows = struct {
    indexes: [mango_clients.max_clients]u8 = undefined,
    count: usize = 0,

    /// The client list indexes of the cell's windows.
    pub fn slice(self: *const CellWindows) []const u8 {
        return self.indexes[0..self.count];
    }
};

/// The monitor the overview is about, as the Mango state reports it.
pub const MonitorInfo = struct {
    name: mango_state.MonitorName = .{},
    area: Geometry = .{},
    /// Bit `n - 1` set when tag `n` is shown on the monitor.
    active_mask: u16 = 0,
    /// Bit `n - 1` set when a window on tag `n` wants attention.
    urgent_mask: u16 = 0,

    /// The focused monitor of `state` (else its first one); empty when
    /// Mango reported none.
    pub fn fromState(state: *const mango_state.MangoState) MonitorInfo {
        const monitor = state.focusedMonitor() orelse first: {
            const all = state.monitorSlice();
            if (all.len == 0) return .{};
            break :first &all[0];
        };
        var info = MonitorInfo{
            .name = monitor.name,
            .area = .{ .x = monitor.x, .y = monitor.y, .width = monitor.width, .height = monitor.height },
        };
        for (monitor.tags, 0..) |tag, index| {
            const bit = @as(u16, 1) << @intCast(index);
            if (tag.active) info.active_mask |= bit;
            if (tag.urgent) info.urgent_mask |= bit;
        }
        return info;
    }
};

/// Everything the overview draws. Large (it holds a client list): keep one
/// in place and fill it with `build`.
pub const Contents = struct {
    clients: ClientList = .{},
    monitor: MonitorInfo = .{},
    cells: [tag_count]CellWindows = @splat(.{}),
    /// The area window positions are scaled from: the monitor's, or the
    /// windows' bounding box when Mango gave no monitor size.
    area: Geometry = .{},
    /// Windows shown in at least one cell.
    window_count: usize = 0,

    /// Sorts the windows of `clients` (filled by the caller) that are on
    /// `monitor` (all of them when its name is unknown) into the cells of
    /// their tags.
    pub fn build(self: *Contents, monitor: MonitorInfo) void {
        self.monitor = monitor;
        self.cells = @splat(.{});
        self.window_count = 0;
        for (self.clients.slice(), 0..) |*client, index| {
            if (!self.isOnMonitor(client)) continue;
            var shown = false;
            for (1..tag_count + 1) |tag| {
                const tag_number: u8 = @intCast(tag);
                if (!client.isOnTag(tag_number)) continue;
                const cell = &self.cells[tag - 1];
                cell.indexes[cell.count] = @intCast(index);
                cell.count += 1;
                shown = true;
            }
            if (shown) self.window_count += 1;
        }
        self.area = if (monitor.area.width > 0 and monitor.area.height > 0) monitor.area else self.boundingBox();
    }

    /// The window at position `position` of cell `cell`.
    pub fn windowAt(self: *const Contents, cell: usize, position: usize) *const mango_clients.Client {
        return &self.clients.clients[self.cells[cell].indexes[position]];
    }

    /// True when tag `cell + 1` is shown on the monitor.
    pub fn isActive(self: *const Contents, cell: usize) bool {
        return self.monitor.active_mask & tagBit(cell) != 0;
    }

    /// True when tag `cell + 1` holds a window that wants attention.
    pub fn isUrgent(self: *const Contents, cell: usize) bool {
        if (self.monitor.urgent_mask & tagBit(cell) != 0) return true;
        for (self.cells[cell].slice()) |index| {
            if (self.clients.clients[index].urgent) return true;
        }
        return false;
    }

    /// The first active tag's cell, or the first cell.
    pub fn firstActiveCell(self: *const Contents) usize {
        for (0..tag_count) |cell| {
            if (self.isActive(cell)) return cell;
        }
        return 0;
    }

    fn isOnMonitor(self: *const Contents, client: *const mango_clients.Client) bool {
        const name = self.monitor.name.slice();
        if (name.len == 0) return true;
        return std.mem.eql(u8, client.monitor.slice(), name);
    }

    // Used when Mango did not give the monitor's size: the area that holds
    // every shown window, so they still keep their places relative to each other.
    fn boundingBox(self: *const Contents) Geometry {
        var left: i32 = std.math.maxInt(i32);
        var top: i32 = std.math.maxInt(i32);
        var right: i32 = std.math.minInt(i32);
        var bottom: i32 = std.math.minInt(i32);
        for (self.cells) |cell| {
            for (cell.slice()) |index| {
                const box = self.clients.clients[index].geometry;
                left = @min(left, box.x);
                top = @min(top, box.y);
                right = @max(right, box.x +| box.width);
                bottom = @max(bottom, box.y +| box.height);
            }
        }
        if (right <= left or bottom <= top) return .{};
        return .{ .x = left, .y = top, .width = right - left, .height = bottom - top };
    }
};

fn tagBit(cell: usize) u16 {
    return @as(u16, 1) << @intCast(cell);
}

const testing = std.testing;

/// A client list for tests: five windows over tags 1, 2 and 5 on DP-1 and
/// one on another monitor.
pub const test_clients_line =
    \\{"clients":[{"id":3,"title":"term","appid":"foot","monitor":"DP-1","tags":[1],"x":0,"y":0,"width":960,"height":1080},
    \\{"id":4,"title":"editor","appid":"code","monitor":"DP-1","tags":[1],"x":960,"y":0,"width":960,"height":1080},
    \\{"id":5,"title":"web","appid":"firefox","monitor":"DP-1","tags":[2,5],"is_urgent":true,"x":0,"y":0,"width":1920,"height":1080},
    \\{"id":6,"title":"music","appid":"mpv","monitor":"DP-1","tags":[5],"is_floating":true,"x":400,"y":300,"width":800,"height":500},
    \\{"id":7,"title":"chat","appid":"chat","monitor":"DP-1","tags":[2],"x":0,"y":0,"width":1920,"height":1080},
    \\{"id":8,"title":"other","appid":"foot","monitor":"HDMI-A-1","tags":[1],"x":1920,"y":0,"width":1280,"height":1024}]}
;

/// Contents built from `test_clients_line` with DP-1 at 1920x1080 on tag 1.
pub fn testContents(contents: *Contents) !void {
    _ = try contents.clients.applyLine(testing.allocator, test_clients_line);
    var monitor = MonitorInfo{ .name = mango_state.MonitorName.of("DP-1"), .area = .{ .width = 1920, .height = 1080 } };
    monitor.active_mask = 1;
    contents.build(monitor);
}

test "windows are sorted into their tags on the monitor" {
    var contents: Contents = .{};
    try testContents(&contents);
    try testing.expectEqual(5, contents.window_count);
    try testing.expectEqual(2, contents.cells[0].count);
    try testing.expectEqual(2, contents.cells[1].count);
    try testing.expectEqual(0, contents.cells[2].count);
    try testing.expectEqual(2, contents.cells[4].count);
    try testing.expectEqual(4, contents.windowAt(0, 1).id);
    try testing.expectEqual(6, contents.windowAt(4, 1).id);
}

test "active and urgent tags are known" {
    var contents: Contents = .{};
    try testContents(&contents);
    try testing.expect(contents.isActive(0) and !contents.isActive(1));
    try testing.expectEqual(0, contents.firstActiveCell());
    try testing.expect(contents.isUrgent(1) and contents.isUrgent(4));
    try testing.expect(!contents.isUrgent(0));
}

test "without a monitor every window counts and the area is their box" {
    var contents: Contents = .{};
    _ = try contents.clients.applyLine(testing.allocator, test_clients_line);
    contents.build(.{});
    try testing.expectEqual(6, contents.window_count);
    try testing.expectEqual(Geometry{ .x = 0, .y = 0, .width = 3200, .height = 1080 }, contents.area);
}

test "a monitor from the Mango state gives its name, area and tags" {
    var state = mango_state.MangoState{};
    state.monitor_count = 1;
    state.monitors[0] = .{ .name = mango_state.MonitorName.of("DP-1"), .focused = true, .width = 1280, .height = 720 };
    state.monitors[0].tags[2] = .{ .active = true, .urgent = true };
    const info = MonitorInfo.fromState(&state);
    try testing.expectEqualStrings("DP-1", info.name.slice());
    try testing.expectEqual(@as(u16, 0b100), info.active_mask);
    try testing.expectEqual(@as(u16, 0b100), info.urgent_mask);
    try testing.expectEqual(@as(i32, 1280), info.area.width);
    try testing.expectEqualStrings("", MonitorInfo.fromState(&.{}).name.slice());
}
