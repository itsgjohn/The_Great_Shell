// SPDX-License-Identifier: GPL-3.0-or-later
//! Drives the prompter on a private bus the way gnome-keyring-daemon does:
//! a client exports a callback object, begins, performs a password prompt,
//! decrypts the secret from the answer, and stops. The answers come from
//! `Prompter.answer` directly, the path a surface also uses.

const std = @import("std");
const posix = std.posix;
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const Interface = @import("../dbus/interface.zig").Interface;
const ExportedObject = @import("../dbus/object.zig").ExportedObject;
const callbacks = @import("../dbus/callbacks.zig");
const TestBus = @import("../dbus/test_bus.zig").TestBus;
const prompter_module = @import("prompter.zig");
const secret_exchange = @import("secret_exchange.zig");
const exchange_wire = @import("exchange_wire.zig");

const Prompter = prompter_module.Prompter;
const callback_path = "/org/gnome/keyring/Prompt/p1";
/// How long a test waits for the other side before failing.
const pump_timeout_ms = 2000;
const pump_step_ms = 20;

/// The client side: what the callback object has been told so far.
const Client = struct {
    bus: Bus,
    exchange: secret_exchange.SecretExchange,
    ready_count: usize = 0,
    done: bool = false,
    reply: [8]u8 = undefined,
    reply_len: usize = 0,
    choice_sent: bool = false,
    wire: exchange_wire.Wire = .{},

    fn onPromptReady(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
        const self: *Client = @ptrCast(@alignCast(context.?));
        const reply = try call.readString();
        @memcpy(self.reply[0..reply.len], reply);
        self.reply_len = reply.len;
        self.choice_sent = try readsChoice(call);
        const text = try call.readString();
        @memcpy(self.wire.bytes[0..text.len], text);
        self.wire.len = text.len;
        self.wire.bytes[text.len] = 0;
        self.ready_count += 1;
    }

    fn onPromptDone(context: ?*anyopaque, _: Message, _: Message) anyerror!void {
        const self: *Client = @ptrCast(@alignCast(context.?));
        self.done = true;
    }

    fn readsChoice(call: Message) !bool {
        if (!try call.enterContainer(.array, "{sv}")) return false;
        var found = false;
        while (try call.enterContainer(.dict_entry, "sv")) {
            found = found or std.mem.eql(u8, try call.readString(), "choice-chosen");
            try call.exitContainer();
        }
        try call.exitContainer();
        return found;
    }

    fn newCall(self: *Client, member: [:0]const u8) !Message {
        const message = try self.bus.newMethodCall(prompter_module.service_name, prompter_module.object_path, prompter_module.interface_name, member);
        errdefer message.unref();
        try message.appendObjectPath(callback_path);
        return message;
    }

    fn send(self: *Client, message: Message) !void {
        defer message.unref();
        try callbacks.callAsync(std.testing.allocator, self.bus, message, failOnError, null);
    }

    fn performPassword(self: *Client, title: [:0]const u8, choice_label: ?[:0]const u8) !void {
        const message = try self.newCall("PerformPrompt");
        try message.appendString("password");
        try message.openContainer(.array, "{sv}");
        try appendTextProp(message, "title", title);
        if (choice_label) |label| try appendTextProp(message, "choice-label", label);
        try message.closeContainer();
        var wire = exchange_wire.Wire{};
        try self.exchange.send(std.testing.io, null, &wire);
        try message.appendString(wire.slice());
        try self.send(message);
    }
};

var call_failed = false;

fn failOnError(_: ?*anyopaque, reply: Message) void {
    if (reply.errorName() != null) call_failed = true;
}

fn appendTextProp(message: Message, key: [:0]const u8, value: [:0]const u8) !void {
    try message.openContainer(.dict_entry, "sv");
    try message.appendString(key);
    try message.openContainer(.variant, "s");
    try message.appendString(value);
    try message.closeContainer();
    try message.closeContainer();
}

const callback_interface: Interface = .{
    .name = prompter_module.callback_interface_name,
    .methods = &.{
        .{ .name = "PromptReady", .in_signature = "sa{sv}s", .handler = Client.onPromptReady },
        .{ .name = "PromptDone", .handler = Client.onPromptDone },
    },
};

// Runs both sides until `condition` holds, like the shell's loop would.
fn pumpUntil(prompter: *Prompter, client: *Client, condition: *const fn (*Prompter, *Client) bool) !void {
    var waited_ms: u32 = 0;
    while (!condition(prompter, client)) {
        if (call_failed) return error.CallFailed;
        if (waited_ms >= pump_timeout_ms) return error.Timeout;
        try prompter.process();
        try client.bus.process();
        var poll_fds = [_]posix.pollfd{ try prompter.pollFd(), .{ .fd = try client.bus.fd(), .events = try client.bus.events(), .revents = 0 } };
        _ = try posix.poll(&poll_fds, pump_step_ms);
        waited_ms += pump_step_ms;
    }
}

fn firstReady(_: *Prompter, client: *Client) bool {
    return client.ready_count >= 1;
}

fn secondReady(_: *Prompter, client: *Client) bool {
    return client.ready_count >= 2;
}

fn promptShown(prompter: *Prompter, _: *Client) bool {
    return prompter.activePrompt() != null;
}

fn promptDone(_: *Prompter, client: *Client) bool {
    return client.done;
}

/// A prompter and a client on one private bus, the client's exchange begun.
const Fixture = struct {
    test_bus: TestBus,
    prompter: *Prompter,
    client: Client,
    object: *ExportedObject,

    fn start(self: *Fixture) !void {
        call_failed = false;
        try self.test_bus.start(std.testing.io);
        errdefer self.test_bus.stop(std.testing.io);
        self.prompter = try Prompter.start(std.testing.allocator, std.testing.io, try Bus.openAddress(self.test_bus.address()));
        errdefer self.prompter.stop();
        self.client = .{ .bus = try Bus.openAddress(self.test_bus.address()), .exchange = try .generate(std.testing.io) };
        self.object = try ExportedObject.create(std.testing.allocator, self.client.bus, callback_path, &callback_interface, &self.client);

        try self.client.send(try self.client.newCall("BeginPrompting"));
        try pumpUntil(self.prompter, &self.client, firstReady);
        // The opening PromptReady has an empty reply and the prompter's key.
        try std.testing.expectEqual(@as(usize, 0), self.client.reply_len);
        var unused = secret_exchange.SecretBuffer{};
        try std.testing.expect(!try self.client.exchange.receive(self.client.wire.slice(), &unused));
    }

    fn stop(self: *Fixture) void {
        self.object.destroy();
        self.client.bus.close();
        self.client.exchange.deinit();
        self.prompter.stop();
        self.test_bus.stop(std.testing.io);
    }

    fn reply(self: *const Fixture) []const u8 {
        return self.client.reply[0..self.client.reply_len];
    }
};

test "a password prompt sends the secret encrypted and ends with PromptDone" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    const client = &fixture.client;

    try client.performPassword("Unlock keyring", null);
    try pumpUntil(fixture.prompter, client, promptShown);
    const prompt = fixture.prompter.activePrompt().?;
    try std.testing.expectEqual(.password, prompt.prompt_type);
    try std.testing.expectEqualStrings("Unlock keyring", prompt.props.title.slice());

    try fixture.prompter.answer(.{ .accepted = true, .secret = "ryoku-test" });
    try std.testing.expect(fixture.prompter.activePrompt() == null);
    try pumpUntil(fixture.prompter, client, secondReady);
    try std.testing.expectEqualStrings("yes", fixture.reply());
    try std.testing.expect(!client.choice_sent);
    // The secret is not on the wire in clear.
    try std.testing.expect(std.mem.indexOf(u8, client.wire.slice(), "ryoku-test") == null);
    var secret = secret_exchange.SecretBuffer{};
    defer secret.clear();
    try std.testing.expect(try client.exchange.receive(client.wire.slice(), &secret));
    try std.testing.expectEqualStrings("ryoku-test", secret.slice());

    try client.send(try client.newCall("StopPrompting"));
    try pumpUntil(fixture.prompter, client, promptDone);
}

test "a cancelled prompt replies no without a secret, with the checkbox state" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    const client = &fixture.client;

    try client.performPassword("Unlock keyring", "Unlock automatically");
    try pumpUntil(fixture.prompter, client, promptShown);
    try fixture.prompter.answer(.{ .accepted = false, .secret = "ignored" });
    try pumpUntil(fixture.prompter, client, secondReady);
    try std.testing.expectEqualStrings("no", fixture.reply());
    try std.testing.expect(client.choice_sent);
    var secret = secret_exchange.SecretBuffer{};
    try std.testing.expect(!try client.exchange.receive(client.wire.slice(), &secret));
}

test "a second prompter finds the name taken" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    const second_bus = try Bus.openAddress(fixture.test_bus.address());
    try std.testing.expectError(error.NameTaken, Prompter.start(std.testing.allocator, std.testing.io, second_bus));
}
