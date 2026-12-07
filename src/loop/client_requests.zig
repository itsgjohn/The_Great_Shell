// SPDX-License-Identifier: GPL-3.0-or-later
//! Takes each client's request off the socket and answers the loop's own
//! commands (`ping`, `quit`, `reload`); every feature command goes to
//! `commands.zig`. Also reloads the config, whether a client asked or the
//! file changed.

const std = @import("std");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const ConfigStore = @import("../config/config_store.zig").ConfigStore;
const protocol = @import("../ipc/protocol.zig");
const server_module = @import("../ipc/server.zig");
const Sources = @import("sources.zig").Sources;
const commands = @import("commands.zig");
const Server = server_module.Server;
const Request = server_module.Request;

/// Same reload as the command; nobody waits for a reply, and a rejected file
/// was already logged by the store, so the old bars simply stay.
pub fn reloadAfterFileChange(
    io: std.Io,
    allocator: std.mem.Allocator,
    bars: *BarSet,
    store: *ConfigStore,
) void {
    var reply_buffer: [protocol.max_reply_length]u8 = undefined;
    _ = reloadReply(io, allocator, bars, store, &reply_buffer);
}

/// What answering a client led to.
pub const ClientOutcome = enum { answered, reloaded, quit };

/// Answers the waiting client and says what the loop must do next.
pub fn answerClient(
    io: std.Io,
    allocator: std.mem.Allocator,
    bars: *BarSet,
    store: *ConfigStore,
    server: *Server,
    sources: *Sources,
) ClientOutcome {
    var request = server.receive(io) catch |err| {
        // One bad client must not take the shell down.
        std.log.warn("ipc: request failed: {s}", .{@errorName(err)});
        return .answered;
    };
    const command = request.command orelse return finishRequest(io, &request, .answered);
    switch (command) {
        .ping => return finishRequest(io, &request, .answered),
        .quit => return finishRequest(io, &request, .quit),
        .reload => {
            replyToReload(io, allocator, bars, store, &request);
            return .reloaded;
        },
        else => {
            const context: commands.Context = .{ .io = io, .allocator = allocator, .bars = bars, .store = store, .sources = sources };
            commands.answer(context, &request, command);
            return .answered;
        },
    }
}

// Sends the usual reply and passes `outcome` back to the caller.
fn finishRequest(io: std.Io, request: *Request, outcome: ClientOutcome) ClientOutcome {
    request.finish(io) catch |err| {
        std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
    };
    return outcome;
}

// Reloads the config, then tells the client how it went.
fn replyToReload(
    io: std.Io,
    allocator: std.mem.Allocator,
    bars: *BarSet,
    store: *ConfigStore,
    request: *Request,
) void {
    var reply_buffer: [protocol.max_reply_length]u8 = undefined;
    const reply = reloadReply(io, allocator, bars, store, &reply_buffer);
    request.respond(io, reply) catch |err| {
        std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
    };
}

// Builds the reply line for a reload; the bad-file case was logged by the store.
fn reloadReply(
    io: std.Io,
    allocator: std.mem.Allocator,
    bars: *BarSet,
    store: *ConfigStore,
    buffer: []u8,
) []const u8 {
    switch (store.load(io, allocator)) {
        .loaded, .missing => {},
        .rejected => |message| return commands.errorLine(buffer, message),
    }
    bars.rebuild(&store.config) catch |err| {
        std.log.err("bar: cannot rebuild after reload: {s}", .{@errorName(err)});
        return commands.errorLine(buffer, @errorName(err));
    };
    std.log.info("config: reloaded, {d} bar(s) shown", .{bars.count()});
    return protocol.okReply(buffer) catch unreachable;
}
