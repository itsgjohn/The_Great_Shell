// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns Mango's window list into the rectangles window mode offers: the
//! windows shown on each output's active tags, moved from Mango's global
//! layout pixels into the output's own, topmost first (fullscreen, then
//! floating, then tiled windows).

const std = @import("std");
const mango_state = @import("../mango/mango_state.zig");
const mango_clients = @import("../mango/mango_clients.zig");
const Selection = @import("selection.zig").Selection;

const MangoState = mango_state.MangoState;
const Monitor = mango_state.Monitor;
const Client = mango_clients.Client;

/// The stacking groups, top to bottom.
const Layer = enum { fullscreen, floating, tiled };

/// Offers `selection` every visible window of `clients` that lies on one
/// of the outputs called `names` (index = the selection's output). Without
/// a monitor in `state` a window counts as shown at the layout origin.
pub fn offer(selection: *Selection, names: []const []const u8, state: ?*const MangoState, clients: *const mango_clients.ClientList) void {
    for (std.enums.values(Layer)) |layer| {
        for (clients.slice()) |*client| {
            if (layerOf(client) != layer or client.minimized) continue;
            const output = indexOfName(names, client.monitor.slice()) orelse continue;
            const monitor = findMonitor(state, client.monitor.slice());
            if (monitor) |shown_on| {
                if (!isShown(client, shown_on)) continue;
            }
            const origin_x = if (monitor) |found| found.x else 0;
            const origin_y = if (monitor) |found| found.y else 0;
            const geometry = client.geometry;
            if (geometry.width <= 0 or geometry.height <= 0) continue;
            selection.addWindow(.{ .output = output, .rect = .{
                .x = geometry.x - origin_x,
                .y = geometry.y - origin_y,
                .width = @intCast(geometry.width),
                .height = @intCast(geometry.height),
            } });
        }
    }
}

fn layerOf(client: *const Client) Layer {
    if (client.fullscreen) return .fullscreen;
    if (client.floating) return .floating;
    return .tiled;
}

fn indexOfName(names: []const []const u8, name: []const u8) ?usize {
    for (names, 0..) |candidate, index| {
        if (std.mem.eql(u8, candidate, name)) return index;
    }
    return null;
}

fn findMonitor(state: ?*const MangoState, name: []const u8) ?*const Monitor {
    const known = state orelse return null;
    for (known.monitorSlice()) |*monitor| {
        if (std.mem.eql(u8, monitor.name.slice(), name)) return monitor;
    }
    return null;
}

// A window is shown when it is on one of its monitor's active tags. A
// monitor that reports no active tag shows everything, as nothing is known.
fn isShown(client: *const Client, monitor: *const Monitor) bool {
    var any_active = false;
    for (monitor.tags, 1..) |tag, tag_number| {
        if (!tag.active) continue;
        any_active = true;
        if (client.isOnTag(@intCast(tag_number))) return true;
    }
    return !any_active;
}

const testing = std.testing;

test "visible windows are offered topmost first in output pixels" {
    var clients = mango_clients.ClientList{};
    const line =
        \\{"clients":[{"id":1,"monitor":"B","tags":[1],"x":1300,"y":10,"width":600,"height":500},
        \\{"id":2,"monitor":"B","tags":[1],"is_floating":true,"x":1400,"y":100,"width":200,"height":150},
        \\{"id":3,"monitor":"B","tags":[2],"x":1280,"y":0,"width":800,"height":600},
        \\{"id":4,"monitor":"C","tags":[1],"x":0,"y":0,"width":10,"height":10}]}
    ;
    _ = try clients.applyLine(testing.allocator, line);
    var state = MangoState{};
    state.monitors[0] = .{ .name = .of("B"), .x = 1280, .y = 0 };
    state.monitors[0].tags[0].active = true;
    state.monitor_count = 1;

    const sizes = [_]@import("area.zig").Size{ .{ .width = 1280, .height = 720 }, .{ .width = 800, .height = 600 } };
    var selection = Selection.init(.window, &sizes);
    offer(&selection, &.{ "A", "B" }, &state, &clients);

    try testing.expectEqual(@as(usize, 2), selection.window_count);
    try testing.expectEqual(@as(i32, 120), selection.windows[0].rect.x);
    try testing.expectEqual(@as(u32, 200), selection.windows[0].rect.width);
    try testing.expectEqual(@as(usize, 1), selection.windows[1].output);
    try testing.expectEqual(@as(i32, 20), selection.windows[1].rect.x);
}
