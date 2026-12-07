// SPDX-License-Identifier: GPL-3.0-or-later
//! Asks Mango where the windows are, for window mode: the monitors and
//! their active tags (from the bars' watch when there is one, else asked
//! once) and `get all-clients`. Without Mango window mode is hidden.

const std = @import("std");
const mango_socket = @import("../mango/mango_socket.zig");
const MangoState = @import("../mango/mango_state.zig").MangoState;
const ClientList = @import("../mango/mango_clients.zig").ClientList;
const Selection = @import("selection.zig").Selection;
const window_targets = @import("window_targets.zig");

/// The one-shot requests used when the bars do not watch Mango.
const monitor_requests = [_][]const u8{ "get all-monitors", "get all-tags" };

/// Offers `selection` the windows Mango shows on the outputs called
/// `names`. `watched` is the bars' Mango state, if they follow Mango.
/// Failures are logged; window mode then has fewer or no windows.
pub fn offerWindows(
    io: std.Io,
    allocator: std.mem.Allocator,
    mango_path: []const u8,
    watched: ?*const MangoState,
    names: []const []const u8,
    selection: *Selection,
) void {
    // Large; on the heap rather than the loop's stack.
    const clients = allocator.create(ClientList) catch return;
    defer allocator.destroy(clients);
    clients.* = .{};
    mango_socket.getClients(io, allocator, mango_path, clients) catch |err| {
        std.log.warn("screenshot: cannot list the windows: {s}", .{@errorName(err)});
        return;
    };
    var asked = MangoState{};
    const state = watched orelse askState(io, allocator, mango_path, &asked);
    window_targets.offer(selection, names, state, clients);
}

fn askState(io: std.Io, allocator: std.mem.Allocator, path: []const u8, state: *MangoState) *const MangoState {
    for (monitor_requests) |request| {
        applyRequest(io, allocator, path, state, request) catch |err| {
            std.log.warn("screenshot: cannot ask Mango \"{s}\": {s}", .{ request, @errorName(err) });
        };
    }
    return state;
}

fn applyRequest(io: std.Io, allocator: std.mem.Allocator, path: []const u8, state: *MangoState, request: []const u8) !void {
    const line = try mango_socket.request(io, allocator, path, request);
    defer allocator.free(line);
    _ = try state.applyLine(allocator, line);
}

// Talking to Mango needs a socket; the headless check covers it.
test {
    std.testing.refAllDecls(@This());
}
