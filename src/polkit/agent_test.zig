// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests for `agent.zig` on a private bus: a stand-in polkitd owns the
//! authority name, accepts (or refuses) the registration and calls
//! `BeginAuthentication`; a shell script plays polkit's helper and accepts
//! only `ryoku-test`. Nothing here talks to the real polkit.

const std = @import("std");
const testing = std.testing;
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const Interface = @import("../dbus/interface.zig").Interface;
const ExportedObject = @import("../dbus/object.zig").ExportedObject;
const callbacks = @import("../dbus/callbacks.zig");
const test_bus_module = @import("../dbus/test_bus.zig");
const schema = @import("../config/schema.zig");
const agent_module = @import("agent.zig");
const conversation_module = @import("conversation.zig");
const test_script = @import("test_script.zig");

const Agent = agent_module.Agent;
const test_wait_ms = 10_000;
const poll_step_ms = 50;

const fake_helper_text =
    \\#!/bin/sh
    \\read -r user
    \\read -r cookie
    \\printf 'PAM_PROMPT_ECHO_OFF Password: \n'
    \\read -r answer
    \\if [ "$answer" = ryoku-test ]; then echo SUCCESS; else echo FAILURE; fi
    \\
;

// The stand-in polkitd's authority object.
const Authority = struct {
    refuse: bool = false,
    registered_session: [16]u8 = undefined,
    registered_len: usize = 0,

    fn register(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
        const self: *Authority = @ptrCast(@alignCast(context.?));
        if (self.refuse) return error.AlreadyRegistered;
        if (!try call.enterContainer(.structure, "sa{sv}")) return error.InvalidArgs;
        _ = try call.readString();
        if (!try call.enterContainer(.array, "{sv}")) return error.InvalidArgs;
        if (!try call.enterContainer(.dict_entry, "sv")) return error.InvalidArgs;
        _ = try call.readString();
        if (!try call.enterContainer(.variant, "s")) return error.InvalidArgs;
        const id = try call.readString();
        @memcpy(self.registered_session[0..id.len], id);
        self.registered_len = id.len;
    }
};

const authority_interface: Interface = .{
    .name = agent_module.authority_interface,
    .methods = &.{.{ .name = "RegisterAuthenticationAgent", .in_signature = "(sa{sv})ss", .handler = Authority.register }},
};

// Keeps the reply to BeginAuthentication.
const Captured = struct {
    message: ?Message = null,

    fn handle(context: ?*anyopaque, message: Message) void {
        const self: *Captured = @ptrCast(@alignCast(context.?));
        self.message = message.ref();
    }
};

const Fixture = struct {
    test_bus: test_bus_module.TestBus,
    polkitd: Bus,
    authority: Authority,
    authority_object: *ExportedObject,
    agent: *Agent,
    tmp: testing.TmpDir,

    fn start(self: *Fixture, refuse: bool) !void {
        try self.test_bus.start(testing.io);
        errdefer self.test_bus.stop(testing.io);
        self.polkitd = try Bus.openAddress(self.test_bus.address());
        errdefer self.polkitd.close();
        _ = try self.polkitd.requestName(agent_module.authority_name);
        self.authority = .{ .refuse = refuse };
        self.authority_object = try ExportedObject.create(testing.allocator, self.polkitd, agent_module.authority_path, &authority_interface, &self.authority);
        errdefer self.authority_object.destroy();

        self.tmp = testing.tmpDir(.{});
        errdefer self.tmp.cleanup();
        var config = schema.Polkit{ .enabled = true };
        const helper = try test_script.write(&self.tmp, "helper", fake_helper_text);
        defer testing.allocator.free(helper);
        const socket = try test_script.absolutePath(&self.tmp, "no-socket");
        defer testing.allocator.free(socket);
        config.helper = try .of(helper);
        config.helper_socket = try .of(socket);
        const agent_bus = try Bus.openAddress(self.test_bus.address());
        self.agent = try Agent.start(testing.allocator, agent_bus, .{ .config = config, .session_id = "test-7" });
    }

    fn stop(self: *Fixture) void {
        self.agent.stop();
        self.authority_object.destroy();
        self.polkitd.close();
        self.tmp.cleanup();
        self.test_bus.stop(testing.io);
    }

    // Runs both sides until `condition` holds.
    fn pumpUntil(self: *Fixture, condition: *const fn (*Fixture) bool) !void {
        var waited_ms: u32 = 0;
        while (!condition(self)) {
            if (waited_ms >= test_wait_ms) return error.Timeout;
            try self.polkitd.process();
            try self.agent.processBus();
            if (condition(self)) return;
            var poll_fds = [_]std.posix.pollfd{
                .{ .fd = try self.polkitd.fd(), .events = try self.polkitd.events(), .revents = 0 },
                try self.agent.busPollFd(),
                .{ .fd = self.agent.helperFd() orelse -1, .events = std.posix.POLL.IN, .revents = 0 },
            };
            _ = try std.posix.poll(&poll_fds, poll_step_ms);
            if (poll_fds[2].revents != 0) self.agent.processHelper();
            waited_ms += poll_step_ms;
        }
    }

    // polkitd asks the agent to authenticate the current user.
    fn begin(self: *Fixture, cookie: [:0]const u8, captured: *Captured) !void {
        const call = try self.polkitd.newMethodCall(try self.agent.bus.uniqueName(), agent_module.agent_path, agent_module.agent_interface_name, "BeginAuthentication");
        defer call.unref();
        try call.appendString("org.ryoku.test");
        try call.appendString("Authentication is required to test");
        try call.appendString("");
        try call.openContainer(.array, "{ss}");
        try call.closeContainer();
        try call.appendString(cookie);
        try call.openContainer(.array, "(sa{sv})");
        try call.openContainer(.structure, "sa{sv}");
        try call.appendString("unix-user");
        try call.openContainer(.array, "{sv}");
        try call.openContainer(.dict_entry, "sv");
        try call.appendString("uid");
        try call.openContainer(.variant, "u");
        try call.appendUint32(std.c.getuid());
        try call.closeContainer();
        try call.closeContainer();
        try call.closeContainer();
        try call.closeContainer();
        try call.closeContainer();
        try callbacks.callAsync(testing.allocator, self.polkitd, call, Captured.handle, captured);
    }

    fn cancelRequest(self: *Fixture, cookie: [:0]const u8) !void {
        const call = try self.polkitd.newMethodCall(try self.agent.bus.uniqueName(), agent_module.agent_path, agent_module.agent_interface_name, "CancelAuthentication");
        defer call.unref();
        try call.appendString(cookie);
        try self.polkitd.send(call);
    }
};

fn registrationDecided(fixture: *Fixture) bool {
    return fixture.agent.registration != .pending;
}

fn questionAsked(fixture: *Fixture) bool {
    const prompt = fixture.agent.activePrompt() orelse return false;
    return prompt.awaiting_answer;
}

var watched_reply: *Captured = undefined;

fn replied(_: *Fixture) bool {
    return watched_reply.message != null;
}

fn waitForReply(fixture: *Fixture, captured: *Captured) !Message {
    watched_reply = captured;
    try fixture.pumpUntil(replied);
    return captured.message.?;
}

test "the agent registers for the session from the environment" {
    var fixture: Fixture = undefined;
    try fixture.start(false);
    defer fixture.stop();
    try fixture.pumpUntil(registrationDecided);
    try testing.expectEqual(agent_module.Registration.registered, fixture.agent.registration);
    try testing.expectEqualStrings("test-7", fixture.authority.registered_session[0..fixture.authority.registered_len]);
}

test "a refused registration leaves the agent refused" {
    // The refusal is logged as a warning on purpose.
    const saved_log_level = testing.log_level;
    testing.log_level = .err;
    defer testing.log_level = saved_log_level;
    var fixture: Fixture = undefined;
    try fixture.start(true);
    defer fixture.stop();
    try fixture.pumpUntil(registrationDecided);
    try testing.expectEqual(agent_module.Registration.refused, fixture.agent.registration);
}

test "the right password gives an empty reply" {
    var fixture: Fixture = undefined;
    try fixture.start(false);
    defer fixture.stop();
    var captured: Captured = .{};
    try fixture.begin("cookie-1", &captured);
    try fixture.pumpUntil(questionAsked);
    const prompt = fixture.agent.activePrompt().?;
    try testing.expectEqualStrings("org.ryoku.test", prompt.action_id);
    try testing.expectEqualStrings("Password: ", prompt.question);
    try fixture.agent.answer("ryoku-test");
    const reply = try waitForReply(&fixture, &captured);
    defer reply.unref();
    try testing.expect(reply.errorName() == null);
    try testing.expect(fixture.agent.activePrompt() == null);
}

test "wrong passwords fail after the last try" {
    var fixture: Fixture = undefined;
    try fixture.start(false);
    defer fixture.stop();
    var captured: Captured = .{};
    try fixture.begin("cookie-2", &captured);
    for (0..conversation_module.max_attempts) |_| {
        try fixture.pumpUntil(questionAsked);
        try fixture.agent.answer("wrong");
    }
    const reply = try waitForReply(&fixture, &captured);
    defer reply.unref();
    try testing.expectEqualStrings(agent_module.failed_error, reply.errorName().?);
    try testing.expectEqualStrings("authentication failed", reply.errorMessage().?);
}

test "polkitd and the user can cancel, and requests wait their turn" {
    var fixture: Fixture = undefined;
    try fixture.start(false);
    defer fixture.stop();
    var first: Captured = .{};
    var second: Captured = .{};
    try fixture.begin("cookie-a", &first);
    try fixture.begin("cookie-b", &second);
    try fixture.pumpUntil(questionAsked);
    try testing.expectEqual(@as(usize, 2), fixture.agent.requests.len);

    try fixture.cancelRequest("cookie-a");
    const first_reply = try waitForReply(&fixture, &first);
    defer first_reply.unref();
    try testing.expectEqualStrings("cancelled by user", first_reply.errorMessage().?);

    try fixture.pumpUntil(questionAsked);
    fixture.agent.cancel();
    const second_reply = try waitForReply(&fixture, &second);
    defer second_reply.unref();
    try testing.expectEqualStrings("cancelled by user", second_reply.errorMessage().?);
    try testing.expect(fixture.agent.activePrompt() == null);
}
