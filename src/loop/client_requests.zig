// SPDX-License-Identifier: GPL-3.0-or-later
//! Answers the shell's clients (`ping`, `quit`, `reload`, `notifications`,
//! `dnd`, `volume`, `brightness`, `launcher`, `power`, `overview`, `lock`,
//! `clipboard`, `controls`, `wallpaper`, `screenshot`, `settings`) and
//! reloads the config, whether a client asked or the file changed.

const std = @import("std");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const ConfigStore = @import("../config/config_store.zig").ConfigStore;
const protocol = @import("../ipc/protocol.zig");
const server_module = @import("../ipc/server.zig");
const Sources = @import("sources.zig").Sources;
const ipc_reply = @import("../notifications/ipc_reply.zig");
const osd_requests = @import("osd_requests.zig");
const ScreenshotWords = @import("screenshot_source.zig").Words;
const settings_requests = @import("../settings/settings_requests.zig");
const SettingsSource = @import("settings_source.zig").SettingsSource;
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
        .ping => {},
        .quit => return finishRequest(io, &request, .quit),
        .notifications, .dnd => {
            replyToNotifications(io, allocator, sources, &request, command);
            return .answered;
        },
        .volume, .brightness => {
            const reply = osd_requests.replyFor(io, sources, &store.config.osd, command, &request);
            request.respond(io, reply.text()) catch |err| {
                std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
            };
            return .answered;
        },
        .launcher => {
            const reply = sources.launcher.reply(request.argument());
            sources.launcher.show(bars);
            request.respond(io, reply) catch |err| {
                std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
            };
            return .answered;
        },
        .power => {
            const reply = sources.power.reply(request.argument());
            sources.power.show(bars);
            request.respond(io, reply) catch |err| {
                std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
            };
            return .answered;
        },
        .controls => {
            const reply = sources.controls.reply(request.argument());
            sources.controls.show(bars);
            request.respond(io, reply) catch |err| {
                std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
            };
            return .answered;
        },
        .overview => {
            const reply = sources.overview.reply(request.argument(), sources.mango.watchedState());
            sources.overview.show(bars);
            request.respond(io, reply) catch |err| {
                std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
            };
            return .answered;
        },
        .clipboard => {
            const reply = sources.clipboard.reply(request.argument(), request.value());
            sources.clipboard.show(bars);
            request.respond(io, reply) catch |err| {
                std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
            };
            return .answered;
        },
        .wallpaper => {
            const reply = sources.wallpaper.reply(bars, request.lineWord(1), request.lineWord(2), request.lineWord(3));
            request.respond(io, reply) catch |err| {
                std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
            };
            return .answered;
        },
        .screenshot => {
            const words: ScreenshotWords = .{ .mode = request.lineWord(1), .flag = request.lineWord(2), .output = request.lineWord(3) };
            const reply = sources.screenshot.reply(words, focusedMonitor(sources), sources.mango.watchedState());
            sources.screenshot.show(bars);
            request.respond(io, reply) catch |err| {
                std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
            };
            return .answered;
        },
        .settings => {
            if (SettingsSource.isWindowVerb(request.lineWord(1))) {
                const reply = sources.settings.reply(request.lineWord(1), request.lineWord(2));
                sources.settings.show(bars);
                request.respond(io, reply) catch |err| {
                    std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
                };
                return .answered;
            }
            replyToSettings(io, allocator, store, &request);
            return .answered;
        },
        .lock => {
            request.respond(io, sources.lockScreen(bars)) catch |err| {
                std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
            };
            return .answered;
        },
        .reload => {
            replyToReload(io, allocator, bars, store, &request);
            return .reloaded;
        },
    }
    return finishRequest(io, &request, .answered);
}

// Runs a `settings get|set|reset` command. A write changes only the file;
// the config watcher reloads the shell from it.
fn replyToSettings(io: std.Io, allocator: std.mem.Allocator, store: *const ConfigStore, request: *Request) void {
    const context: settings_requests.Context = .{ .io = io, .allocator = allocator, .config = &store.config, .file_path = store.filePath() };
    const words: settings_requests.Words = .{ .verb = request.lineWord(1), .target = request.lineWord(2), .value = request.lineRest(3) };
    var buffer: [protocol.max_reply_length]u8 = undefined;
    request.respond(io, settings_requests.reply(context, words, &buffer)) catch |err| {
        std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
    };
}

// The name of the monitor Mango says is focused, when Mango is followed.
fn focusedMonitor(sources: *const Sources) ?[]const u8 {
    const state = sources.mango.watchedState() orelse return null;
    const monitor = state.focusedMonitor() orelse return null;
    return monitor.name.slice();
}

// Sends the usual reply and passes `outcome` back to the caller.
fn finishRequest(io: std.Io, request: *Request, outcome: ClientOutcome) ClientOutcome {
    request.finish(io) catch |err| {
        std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
    };
    return outcome;
}

// Runs a `notifications` or `dnd` command and sends what it printed.
fn replyToNotifications(
    io: std.Io,
    allocator: std.mem.Allocator,
    sources: *Sources,
    request: *Request,
    command: protocol.Command,
) void {
    const reply = ipc_reply.replyFor(allocator, sources.notifications.server, command, request.argument()) catch |err| {
        std.log.warn("ipc: cannot build the reply: {s}", .{@errorName(err)});
        finishWithError(io, request, @errorName(err));
        return;
    };
    defer allocator.free(reply);
    request.respond(io, reply) catch |err| {
        std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
    };
}

fn finishWithError(io: std.Io, request: *Request, message: []const u8) void {
    var buffer: [protocol.max_reply_length]u8 = undefined;
    request.respond(io, errorLine(&buffer, message)) catch |err| {
        std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
    };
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
        .rejected => |message| return errorLine(buffer, message),
    }
    bars.rebuild(&store.config) catch |err| {
        std.log.err("bar: cannot rebuild after reload: {s}", .{@errorName(err)});
        return errorLine(buffer, @errorName(err));
    };
    std.log.info("config: reloaded, {d} bar(s) shown", .{bars.count()});
    return protocol.okReply(buffer) catch unreachable;
}

// `max_reply_length` is more than any message here needs, so this cannot fail.
fn errorLine(buffer: []u8, message: []const u8) []const u8 {
    return protocol.errorReply(buffer, message) catch unreachable;
}

test "an error line fits the reply buffer even for a long message" {
    var buffer: [protocol.max_reply_length]u8 = undefined;
    const long_message: [protocol.max_reply_length]u8 = @splat('x');
    const line = errorLine(&buffer, &long_message);
    try std.testing.expect(std.mem.endsWith(u8, line, "\n"));
    try std.testing.expect(line.len <= buffer.len);
}
