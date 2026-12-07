// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests for `server.zig`: a client on a private bus calls the notification
//! service and listens to its signals.

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const callbacks = @import("../dbus/callbacks.zig");
const test_bus_module = @import("../dbus/test_bus.zig");
const server_module = @import("server.zig");
const store_module = @import("notification_store.zig");
const notification_module = @import("notification.zig");
const monotonic = @import("../anim/monotonic.zig");

const Server = server_module.Server;

const test_settings = store_module.Settings{ .default_timeout_ms = 5000, .max_popups = 3, .history_size = 10, .dnd = false };
const critical_urgency: u8 = 2;
const pump_step_ms = 20;
const pump_limit_ms = 5000;

// What the client saw: the last reply and the signals.
const Seen = struct {
    reply: ?Message = null,
    reply_done: bool = false,
    closed_count: usize = 0,
    closed_id: u32 = 0,
    closed_reason: u32 = 0,
    action_count: usize = 0,
    action_id: u32 = 0,
    action_key: notification_module.ActionKeyText = .{},

    fn onReply(context: ?*anyopaque, message: Message) void {
        const self: *Seen = @ptrCast(@alignCast(context.?));
        self.release();
        self.reply = message.ref();
        self.reply_done = true;
    }

    fn onSignal(context: ?*anyopaque, message: Message) void {
        const self: *Seen = @ptrCast(@alignCast(context.?));
        const member = message.member() orelse return;
        if (std.mem.eql(u8, member, "NotificationClosed")) {
            self.closed_id = message.readUint32() catch return;
            self.closed_reason = message.readUint32() catch return;
            self.closed_count += 1;
        } else if (std.mem.eql(u8, member, "ActionInvoked")) {
            self.action_id = message.readUint32() catch return;
            self.action_key = notification_module.ActionKeyText.of(message.readString() catch return);
            self.action_count += 1;
        }
    }

    fn release(self: *Seen) void {
        if (self.reply) |message| message.unref();
        self.reply = null;
    }
};

const Fixture = struct {
    test_bus: test_bus_module.TestBus,
    server: *Server,
    client: Bus,
    seen: Seen,
    match: *callbacks.Match,

    fn start(self: *Fixture) !void {
        try self.test_bus.start(std.testing.io);
        errdefer self.test_bus.stop(std.testing.io);
        const server_bus = try Bus.openAddress(self.test_bus.address());
        self.server = try Server.start(std.testing.allocator, server_bus, test_settings);
        errdefer self.server.stop();
        self.client = try Bus.openAddress(self.test_bus.address());
        errdefer self.client.close();
        self.seen = .{};
        self.match = try callbacks.addMatch(
            std.testing.allocator,
            self.client,
            "type='signal',interface='org.freedesktop.Notifications'",
            Seen.onSignal,
            &self.seen,
        );
    }

    fn stop(self: *Fixture) void {
        self.match.remove();
        self.seen.release();
        self.client.close();
        self.server.stop();
        self.test_bus.stop(std.testing.io);
    }

    // Runs both ends until `condition` holds. The server goes through
    // `process` (not just its bus), so its expiry timers run too.
    fn pump(self: *Fixture, condition: *const fn (?*anyopaque) bool) !void {
        // A real deadline: poll returns early on every message, so counting
        // poll steps would time out too soon when the bus is busy.
        const deadline_ms = monotonic.nowMs() + pump_limit_ms;
        while (!condition(&self.seen)) {
            if (monotonic.nowMs() >= deadline_ms) return error.Timeout;
            _ = try self.server.process();
            try self.client.process();
            if (condition(&self.seen)) return;
            var poll_fds = [_]std.posix.pollfd{
                try self.server.pollFd(),
                .{ .fd = try self.client.fd(), .events = try self.client.events(), .revents = 0 },
            };
            _ = try std.posix.poll(&poll_fds, pump_step_ms);
        }
    }

    fn newCall(self: *Fixture, member: [:0]const u8) !Message {
        return self.client.newMethodCall(server_module.service_name, server_module.object_path, server_module.service_name, member);
    }

    // Sends `request` and waits for the reply, kept in `seen.reply`.
    fn send(self: *Fixture, request: Message) !Message {
        self.seen.reply_done = false;
        try callbacks.callAsync(std.testing.allocator, self.client, request, Seen.onReply, &self.seen);
        try self.pump(replyDone);
        return self.seen.reply.?;
    }

    fn notify(self: *Fixture, args: NotifyArgs) !u32 {
        const request = try self.newCall("Notify");
        defer request.unref();
        try args.append(request);
        const reply = try self.send(request);
        try std.testing.expect(reply.errorName() == null);
        return reply.readUint32();
    }

    fn close(self: *Fixture, id: u32) !void {
        const request = try self.newCall("CloseNotification");
        defer request.unref();
        try request.appendUint32(id);
        _ = try self.send(request);
    }
};

fn replyDone(context: ?*anyopaque) bool {
    const seen: *Seen = @ptrCast(@alignCast(context.?));
    return seen.reply_done;
}

fn closedSeen(context: ?*anyopaque) bool {
    const seen: *Seen = @ptrCast(@alignCast(context.?));
    return seen.closed_count > 0;
}

fn actionSeen(context: ?*anyopaque) bool {
    const seen: *Seen = @ptrCast(@alignCast(context.?));
    return seen.action_count > 0 and seen.closed_count > 0;
}

const NotifyArgs = struct {
    app: [:0]const u8 = "tester",
    replaces_id: u32 = 0,
    icon: [:0]const u8 = "",
    summary: [:0]const u8 = "Hello",
    body: [:0]const u8 = "",
    actions: []const [:0]const u8 = &.{},
    urgency: ?u8 = null,
    transient: bool = false,
    with_image: bool = false,
    timeout_ms: i32 = -1,

    fn append(self: NotifyArgs, request: Message) !void {
        try request.appendString(self.app);
        try request.appendUint32(self.replaces_id);
        try request.appendString(self.icon);
        try request.appendString(self.summary);
        try request.appendString(self.body);
        try request.appendStringArray(self.actions);
        try request.openContainer(.array, "{sv}");
        if (self.urgency) |urgency| try appendHint(request, "urgency", "y", urgency);
        if (self.transient) try appendHint(request, "transient", "b", true);
        if (self.with_image) try appendImageHint(request);
        try request.closeContainer();
        try request.appendInt32(self.timeout_ms);
    }
};

fn appendHint(request: Message, key: [:0]const u8, comptime signature: [:0]const u8, value: anytype) !void {
    try request.openContainer(.dict_entry, "sv");
    try request.appendString(key);
    try request.openContainer(.variant, signature);
    if (signature[0] == 'y') try request.appendByte(value) else try request.appendBool(value);
    try request.closeContainer();
    try request.closeContainer();
}

// A 1x1 opaque red pixel as three-channel data.
fn appendImageHint(request: Message) !void {
    try request.openContainer(.dict_entry, "sv");
    try request.appendString("image-data");
    try request.openContainer(.variant, "(iiibiiay)");
    try request.openContainer(.structure, "iiibiiay");
    try request.appendInt32(1);
    try request.appendInt32(1);
    try request.appendInt32(3);
    try request.appendBool(false);
    try request.appendInt32(8);
    try request.appendInt32(3);
    try request.appendBytes(&.{ 255, 0, 0 });
    try request.closeContainer();
    try request.closeContainer();
    try request.closeContainer();
}

test "Notify returns an id and the notification is stored" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();

    const id = try fixture.notify(.{ .summary = "Build done", .body = "all green" });

    try std.testing.expect(id != 0);
    const entry = fixture.server.store.find(id).?;
    try std.testing.expectEqualStrings("tester", entry.notification.app_name.slice());
    try std.testing.expectEqualStrings("Build done", entry.notification.summary.slice());
    try std.testing.expect(entry.popup);
    try std.testing.expectEqual(@as(usize, 0), fixture.seen.closed_count);
}

test "hints, actions and the image are read" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();

    const id = try fixture.notify(.{
        .urgency = critical_urgency,
        .transient = true,
        .with_image = true,
        .actions = &.{ "default", "Open", "later", "Later" },
    });

    const notification = fixture.server.store.find(id).?.notification;
    try std.testing.expectEqual(notification_module.Urgency.critical, notification.urgency);
    try std.testing.expect(notification.transient);
    try std.testing.expectEqual(@as(usize, 2), notification.actionSlice().len);
    try std.testing.expectEqualStrings("Later", notification.actionSlice()[1].label.slice());
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, notification.image.?.pixels);
    // Transient: shown but not listed.
    try std.testing.expectEqual(@as(usize, 0), fixture.server.store.historyCount());
}

test "GetCapabilities and GetServerInformation answer" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();

    const capabilities = try fixture.newCall("GetCapabilities");
    defer capabilities.unref();
    const reply = try fixture.send(capabilities);
    try std.testing.expect(try reply.enterContainer(.array, "s"));
    var seen_persistence = false;
    while (try reply.nextArrayString()) |name| {
        if (std.mem.eql(u8, name, "persistence")) seen_persistence = true;
    }
    try std.testing.expect(seen_persistence);

    const information = try fixture.newCall("GetServerInformation");
    defer information.unref();
    const information_reply = try fixture.send(information);
    try std.testing.expectEqualStrings("ryoku-shell", try information_reply.readString());
    try std.testing.expectEqualStrings("Ryoku", try information_reply.readString());
    _ = try information_reply.readString();
    try std.testing.expectEqualStrings("1.2", try information_reply.readString());
}

test "CloseNotification emits NotificationClosed with reason 3" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    const id = try fixture.notify(.{});

    try fixture.close(id);
    try fixture.pump(closedSeen);

    try std.testing.expectEqual(id, fixture.seen.closed_id);
    try std.testing.expectEqual(@as(u32, 3), fixture.seen.closed_reason);
    try std.testing.expectEqual(@as(usize, 1), fixture.seen.closed_count);
}

test "an action emits ActionInvoked and then closes as dismissed" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    const id = try fixture.notify(.{ .actions = &.{ "default", "Open" } });

    try std.testing.expect(!fixture.server.invokeAction(id, "nope"));
    try std.testing.expect(fixture.server.invokeAction(id, "default"));
    try fixture.pump(actionSeen);

    try std.testing.expectEqual(id, fixture.seen.action_id);
    try std.testing.expectEqualStrings("default", fixture.seen.action_key.slice());
    try std.testing.expectEqual(@as(u32, 2), fixture.seen.closed_reason);
}

test "a notification expires after its timeout" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    const id = try fixture.notify(.{ .timeout_ms = 100 });
    try std.testing.expect(try fixture.server.timeoutMs() >= 0);

    try fixture.pump(closedSeen);

    try std.testing.expectEqual(id, fixture.seen.closed_id);
    try std.testing.expectEqual(@as(u32, 1), fixture.seen.closed_reason);
    try std.testing.expectEqual(@as(i32, -1), try fixture.server.timeoutMs());
}

test "the history lists one line per notification" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    const first = try fixture.notify(.{ .app = "mail", .summary = "one" });
    const second = try fixture.notify(.{ .app = "chat", .summary = "two\nlines" });

    var text: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer text.deinit();
    try fixture.server.writeHistory(&text.writer);

    var expected: [64]u8 = undefined;
    const want = try std.fmt.bufPrint(&expected, "{d}\tchat\ttwo lines\n{d}\tmail\tone\n", .{ second, first });
    try std.testing.expectEqualStrings(want, text.written());
}

test "a second server finds the name taken" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    const other_bus = try Bus.openAddress(fixture.test_bus.address());
    try std.testing.expectError(error.NameTaken, Server.start(std.testing.allocator, other_bus, test_settings));
}

test "the shell posts its own notification without a sender" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    var own = notification_module.Notification{};
    own.app_name = notification_module.AppNameText.of("Screenshot");
    own.summary = notification_module.SummaryText.of("Screenshot saved");
    own.addAction("open-folder", "Open folder");

    const id = try fixture.server.postInternal(own);

    const entry = fixture.server.store.find(id).?;
    try std.testing.expect(entry.open and entry.in_history);
    try std.testing.expect(entry.notification.received_unix_s > 0);
    try std.testing.expect(fixture.server.invokeAction(id, "open-folder"));
}
