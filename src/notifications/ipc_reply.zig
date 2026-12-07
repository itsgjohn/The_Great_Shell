// SPDX-License-Identifier: GPL-3.0-or-later
//! Answers the `notifications` and `dnd` commands of `ryoku-shell`: the text
//! the client prints, built from the running server.

const std = @import("std");
const protocol = @import("../ipc/protocol.zig");
const Server = @import("server.zig").Server;

const disabled_reply = "err notifications are disabled\n";
const notifications_usage_reply = "err usage: notifications list|clear\n";
const dnd_usage_reply = "err usage: dnd on|off|toggle\n";
const ok_reply = "ok\n";

/// The reply line(s) for `command` with `argument`, owned by the caller.
/// `server` is null while notifications are off in the config.
pub fn replyFor(allocator: std.mem.Allocator, server: ?*Server, command: protocol.Command, argument: ?[]const u8) ![]u8 {
    const running = server orelse return allocator.dupe(u8, disabled_reply);
    return switch (command) {
        .notifications => notificationsReply(allocator, running, argument orelse ""),
        .dnd => dndReply(allocator, running, argument orelse ""),
        else => unreachable,
    };
}

fn notificationsReply(allocator: std.mem.Allocator, server: *Server, argument: []const u8) ![]u8 {
    if (std.mem.eql(u8, argument, "clear")) {
        server.clear();
        return allocator.dupe(u8, ok_reply);
    }
    if (!std.mem.eql(u8, argument, "list")) return allocator.dupe(u8, notifications_usage_reply);
    var text: std.Io.Writer.Allocating = .init(allocator);
    errdefer text.deinit();
    try server.writeHistory(&text.writer);
    // An empty history is plain success: the client prints nothing.
    if (text.written().len == 0) try text.writer.writeAll(ok_reply);
    return text.toOwnedSlice();
}

fn dndReply(allocator: std.mem.Allocator, server: *Server, argument: []const u8) ![]u8 {
    const was_on = server.store.settings.dnd;
    const on = if (std.mem.eql(u8, argument, "on"))
        true
    else if (std.mem.eql(u8, argument, "off"))
        false
    else if (std.mem.eql(u8, argument, "toggle"))
        !was_on
    else
        return allocator.dupe(u8, dnd_usage_reply);
    if (on != was_on) server.setDnd(on);
    return allocator.dupe(u8, if (on) "on\n" else "off\n");
}

const TestBus = @import("../dbus/test_bus.zig").TestBus;
const Bus = @import("../dbus/bus.zig").Bus;
const notification = @import("notification.zig");

fn startTestServer(test_bus: *TestBus) !*Server {
    try test_bus.start(std.testing.io);
    errdefer test_bus.stop(std.testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    return Server.start(std.testing.allocator, bus, .{ .default_timeout_ms = 5000, .max_popups = 3, .history_size = 10, .dnd = false });
}

fn expectReply(server: ?*Server, command: protocol.Command, argument: ?[]const u8, expected: []const u8) !void {
    const reply = try replyFor(std.testing.allocator, server, command, argument);
    defer std.testing.allocator.free(reply);
    try std.testing.expectEqualStrings(expected, reply);
}

test "commands on a disabled server say so" {
    try expectReply(null, .notifications, "list", disabled_reply);
    try expectReply(null, .dnd, "on", disabled_reply);
}

test "list, clear and dnd answer from the server" {
    var test_bus: TestBus = undefined;
    const server = try startTestServer(&test_bus);
    defer test_bus.stop(std.testing.io);
    defer server.stop();

    try expectReply(server, .notifications, "list", ok_reply);
    var incoming = notification.Incoming{ .notification = .{} };
    incoming.notification.app_name = notification.AppNameText.of("mail");
    incoming.notification.summary = notification.SummaryText.of("Hi");
    const id = try server.store.add(incoming, 0);
    var expected: [32]u8 = undefined;
    try expectReply(server, .notifications, "list", try std.fmt.bufPrint(&expected, "{d}\tmail\tHi\n", .{id}));

    try expectReply(server, .dnd, "toggle", "on\n");
    try std.testing.expect(server.store.settings.dnd);
    try expectReply(server, .dnd, "off", "off\n");
    try expectReply(server, .dnd, null, dnd_usage_reply);

    try expectReply(server, .notifications, "clear", ok_reply);
    try expectReply(server, .notifications, "list", ok_reply);
    try expectReply(server, .notifications, "bogus", notifications_usage_reply);
}
