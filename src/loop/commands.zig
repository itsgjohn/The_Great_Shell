// SPDX-License-Identifier: GPL-3.0-or-later
//! Answers the features' commands over IPC (`launcher show`, `clipboard copy
//! 3`, `volume up`, ...). For each one it parses the verb, runs the feature's
//! command, shows the result and sends the one reply line. The loop's own
//! commands (`ping`, `quit`, `reload`) stay in `client_requests.zig`.
//!
//! Replies are `ok`, `disabled`, `err usage: ...` or the feature's own text.
//! A feature whose verbs are single words gets its usage line from its `Verb`
//! enum (`usageLine`); features with more words give their own.

const std = @import("std");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const ConfigStore = @import("../config/config_store.zig").ConfigStore;
const protocol = @import("../ipc/protocol.zig");
const Request = @import("../ipc/server.zig").Request;
const Sources = @import("sources.zig").Sources;
const ipc_reply = @import("../notifications/ipc_reply.zig");
const osd_requests = @import("osd_requests.zig");
const ScreenshotWords = @import("screenshot_source.zig").Words;
const settings_requests = @import("../settings/settings_requests.zig");
const launcher_module = @import("../launcher/launcher.zig");
const power_menu = @import("../power/power_menu.zig");
const control_centre = @import("../controls/control_centre.zig");
const overview_model = @import("../overview/overview_model.zig");
const settings_window = @import("../settings/settings_window.zig");

/// The reply to a command that did what it was asked.
pub const ok_reply = "ok\n";
/// The reply to a command for a feature that is turned off.
pub const disabled_reply = "disabled\n";
const unknown_section_reply = "err unknown section\n";

const launcher_usage = usageLine("launcher", launcher_module.Verb);
const power_usage = usageLine("power", power_menu.Verb);
const controls_usage = usageLine("controls", control_centre.Verb);
const overview_usage = usageLine("overview", overview_model.Verb);

/// What a command needs from the loop. Nothing here is owned.
pub const Context = struct {
    io: std.Io,
    /// Only for replies that must be built on the heap (the notification
    /// list) and for settings writes; both free what they take.
    allocator: std.mem.Allocator,
    bars: *BarSet,
    store: *ConfigStore,
    sources: *Sources,
};

/// The usage line `err usage: <feature> a|b|c\n`, built from the verbs of
/// `Verb` in the order they are declared.
pub fn usageLine(comptime feature: []const u8, comptime Verb: type) []const u8 {
    comptime {
        var line: []const u8 = "err usage: " ++ feature ++ " ";
        for (@typeInfo(Verb).@"enum".field_names, 0..) |name, index| {
            if (index > 0) line = line ++ "|";
            line = line ++ name;
        }
        const finished = line ++ "\n";
        return finished;
    }
}

/// The verb `word` names, or null when it names none (or is missing).
pub fn parseVerb(comptime Verb: type, word: ?[]const u8) ?Verb {
    return std.meta.stringToEnum(Verb, word orelse return null);
}

/// Answers `request`, whose first word is `command`, and sends the reply.
/// `ping`, `quit` and `reload` are the loop's, so they never come here.
pub fn answer(context: Context, request: *Request, command: protocol.Command) void {
    var buffer: [protocol.max_reply_length]u8 = undefined;
    const reply = replyFor(context, request, command, &buffer);
    defer if (reply.owned) |bytes| context.allocator.free(bytes);
    request.respond(context.io, reply.text) catch |err| {
        std.log.warn("ipc: cannot reply: {s}", .{@errorName(err)});
    };
}

/// A reply line. Most are constants or built in the caller's buffer; the
/// notification list is built on the heap, and `owned` says what to free.
const Reply = struct {
    text: []const u8,
    owned: ?[]u8 = null,

    fn fixed(text: []const u8) Reply {
        return .{ .text = text };
    }
};

// Runs `command` and returns its reply; `buffer` holds a built reply.
fn replyFor(context: Context, request: *Request, command: protocol.Command, buffer: []u8) Reply {
    const sources = context.sources;
    return switch (command) {
        .ping, .quit, .reload => unreachable,
        .notifications, .dnd => notificationsReply(context, request, command, buffer),
        .volume, .brightness => .fixed(osd_requests.replyFor(buffer, context.io, sources, &context.store.config.osd, command, request)),
        .launcher => .fixed(launcherReply(context, request.argument())),
        .power => .fixed(powerReply(context, request.argument())),
        .controls => .fixed(controlsReply(context, request.argument())),
        .overview => .fixed(overviewReply(context, request.argument())),
        .settings => .fixed(settingsReply(context, request, buffer)),
        .clipboard => .fixed(clipboardReply(context, request)),
        .screenshot => .fixed(screenshotReply(context, request)),
        .wallpaper => .fixed(sources.wallpaper.reply(context.bars, request.lineWord(1), request.lineWord(2), request.lineWord(3))),
        .lock => .fixed(sources.lockScreen(context.bars)),
    };
}

// The reply for a command that either ran or found its feature off.
fn doneReply(result: anytype) []const u8 {
    return switch (result) {
        .done => ok_reply,
        .disabled => disabled_reply,
    };
}

fn launcherReply(context: Context, word: ?[]const u8) []const u8 {
    const verb = parseVerb(launcher_module.Verb, word) orelse return launcher_usage;
    const reply = doneReply(context.sources.launcher.command(verb));
    context.sources.launcher.show(context.bars);
    return reply;
}

fn powerReply(context: Context, word: ?[]const u8) []const u8 {
    const verb = parseVerb(power_menu.Verb, word) orelse return power_usage;
    const reply = doneReply(context.sources.power.command(verb));
    context.sources.power.show(context.bars);
    return reply;
}

fn controlsReply(context: Context, word: ?[]const u8) []const u8 {
    const verb = parseVerb(control_centre.Verb, word) orelse return controls_usage;
    const reply = doneReply(context.sources.controls.command(verb));
    context.sources.controls.show(context.bars);
    return reply;
}

fn overviewReply(context: Context, word: ?[]const u8) []const u8 {
    const verb = parseVerb(overview_model.Verb, word) orelse return overview_usage;
    const reply = doneReply(context.sources.overview.command(verb, context.sources.mango.watchedState()));
    context.sources.overview.show(context.bars);
    return reply;
}

// `settings toggle|show|hide [section]` drives the window; every other verb
// (`get`, `set`, `reset`, or none) reads or writes the file. A write changes
// only the file; the config watcher reloads the shell from it.
fn settingsReply(context: Context, request: *const Request, buffer: []u8) []const u8 {
    if (parseVerb(settings_window.Verb, request.lineWord(1))) |verb| {
        const reply = switch (context.sources.settings.command(verb, request.lineWord(2))) {
            .done => ok_reply,
            .disabled => disabled_reply,
            .unknown_section => unknown_section_reply,
        };
        context.sources.settings.show(context.bars);
        return reply;
    }
    const store = context.store;
    const file_context: settings_requests.Context = .{ .io = context.io, .allocator = context.allocator, .config = &store.config, .file_path = store.filePath() };
    const words: settings_requests.Words = .{ .verb = request.lineWord(1), .target = request.lineWord(2), .value = request.lineRest(3) };
    return settings_requests.reply(file_context, words, buffer);
}

// Clipboard verbs take an extra word (`copy <index>`), so the source parses them.
fn clipboardReply(context: Context, request: *const Request) []const u8 {
    const reply = context.sources.clipboard.reply(request.argument(), request.value());
    context.sources.clipboard.show(context.bars);
    return reply;
}

// Screenshot verbs take a flag and an output, so the source parses them.
fn screenshotReply(context: Context, request: *const Request) []const u8 {
    const sources = context.sources;
    const words: ScreenshotWords = .{ .mode = request.lineWord(1), .flag = request.lineWord(2), .output = request.lineWord(3) };
    const reply = sources.screenshot.reply(words, focusedMonitor(sources), sources.mango.watchedState());
    sources.screenshot.show(context.bars);
    return reply;
}

// The name of the monitor Mango says is focused, when Mango is followed.
fn focusedMonitor(sources: *const Sources) ?[]const u8 {
    const state = sources.mango.watchedState() orelse return null;
    const monitor = state.focusedMonitor() orelse return null;
    return monitor.name.slice();
}

// Runs a `notifications` or `dnd` command; the reply is built on the heap.
fn notificationsReply(context: Context, request: *const Request, command: protocol.Command, buffer: []u8) Reply {
    const server = context.sources.notifications.server;
    const text = ipc_reply.replyFor(context.allocator, server, command, request.argument()) catch |err| {
        std.log.warn("ipc: cannot build the reply: {s}", .{@errorName(err)});
        return .fixed(errorLine(buffer, @errorName(err)));
    };
    return .{ .text = text, .owned = text };
}

/// `err <message>\n` in `buffer`. `max_reply_length` is more than any
/// message the shell sends needs, so this cannot fail.
pub fn errorLine(buffer: []u8, message: []const u8) []const u8 {
    return protocol.errorReply(buffer, message) catch unreachable;
}

test "the usage line lists the verbs in order" {
    try std.testing.expectEqualStrings("err usage: launcher toggle|show|hide\n", launcher_usage);
    try std.testing.expectEqualStrings("err usage: power toggle|show|hide\n", power_usage);
    try std.testing.expectEqualStrings("err usage: controls toggle|show|hide\n", controls_usage);
    try std.testing.expectEqualStrings("err usage: overview toggle|show|hide\n", overview_usage);
}

test "a verb is parsed only from a known word" {
    const Verb = enum { toggle, show, hide };
    try std.testing.expectEqual(Verb.show, parseVerb(Verb, "show").?);
    try std.testing.expect(parseVerb(Verb, "bogus") == null);
    try std.testing.expect(parseVerb(Verb, null) == null);
}

test "a done or disabled result has its reply" {
    try std.testing.expectEqualStrings(ok_reply, doneReply(launcher_module.CommandResult.done));
    try std.testing.expectEqualStrings(disabled_reply, doneReply(power_menu.CommandResult.disabled));
}

test "an error line fits the reply buffer even for a long message" {
    var buffer: [protocol.max_reply_length]u8 = undefined;
    const long_message: [protocol.max_reply_length]u8 = @splat('x');
    const line = errorLine(&buffer, &long_message);
    try std.testing.expect(std.mem.endsWith(u8, line, "\n"));
    try std.testing.expect(line.len <= buffer.len);
}
