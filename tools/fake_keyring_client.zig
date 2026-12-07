// SPDX-License-Identifier: GPL-3.0-or-later
//! `fake-keyring-client`: plays gnome-keyring-daemon against the shell's
//! keyring prompter on the session bus that `DBUS_SESSION_BUS_ADDRESS`
//! names (a private test bus, never the real one). It exports a callback
//! object, calls `BeginPrompting`, finishes the `sx-aes-1` exchange,
//! performs one prompt, waits for `PromptReady`, decrypts the secret and
//! compares it with the expected one, then calls `StopPrompting` and waits
//! for `PromptDone`.
//! Prints `reply <yes|no>`, then for a password prompt `secret ok`,
//! `secret wrong` or `no secret`, then `done`.
//! Exit status: 0 when the reply is yes (and the secret matched), 1 when not,
//! 2 for bad arguments, 3 when the prompter did not answer in time.
//! Usage: fake-keyring-client <expected secret> [password|confirm] [timeout seconds]

const std = @import("std");
const dbus = @import("dbus");
const secret_exchange = @import("keyring_exchange");
const Bus = dbus.Bus;
const Message = dbus.Message;

const prompter_name = "org.gnome.keyring.SystemPrompter";
const prompter_path = "/org/gnome/keyring/Prompter";
const prompter_interface = "org.gnome.keyring.internal.Prompter";
const callback_interface_name = "org.gnome.keyring.internal.Prompter.Callback";
const callback_path = "/org/gnome/keyring/Prompt/p1";

const usage_text = "Usage: fake-keyring-client <expected secret> [password|confirm] [timeout seconds]\n";
const success_status = 0;
const mismatch_status = 1;
const usage_status = 2;
const timeout_status = 3;
const default_timeout_s = 10;
const max_timeout_s = 600;
const reply_capacity = 16;

/// What the callback object has been told so far.
const Received = struct {
    ready_count: usize = 0,
    done: bool = false,
    reply: [reply_capacity]u8 = undefined,
    reply_len: usize = 0,
    wire: secret_exchange.Wire = .{},
};
var received = Received{};

/// The parsed command line.
const Options = struct {
    expected: []const u8,
    prompt_type: [:0]const u8 = "password",
    timeout_ms: i64 = default_timeout_s * std.time.ms_per_s,
};

/// Runs one prompt against the prompter; see the file comment.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const options = parseOptions(args) orelse {
        try std.Io.File.stderr().writeStreamingAll(init.io, usage_text);
        return usage_status;
    };

    const bus = try Bus.openSession();
    defer bus.close();
    const object = try dbus.ExportedObject.create(init.gpa, bus, callback_path, &callback_interface, null);
    defer object.destroy();
    var exchange = try secret_exchange.SecretExchange.generate(init.io);
    defer exchange.deinit();
    const deadline_ms = monotonicNowMs() + options.timeout_ms;

    try callWithPath(bus, "BeginPrompting");
    if (!try waitFor(bus, deadline_ms, readyCountReached, 1)) return timedOut(init.io);
    var unused = secret_exchange.SecretBuffer{};
    _ = try exchange.receive(received.wire.slice(), &unused);

    try performPrompt(bus, init.io, &exchange, options.prompt_type);
    if (!try waitFor(bus, deadline_ms, readyCountReached, 2)) return timedOut(init.io);
    const status = try reportAnswer(init.io, &exchange, options);

    try callWithPath(bus, "StopPrompting");
    if (!try waitFor(bus, deadline_ms, doneReached, 0)) return timedOut(init.io);
    try say(init.io, "done\n");
    return status;
}

fn parseOptions(args: []const [:0]const u8) ?Options {
    if (args.len < 2 or args.len > 4) return null;
    var options = Options{ .expected = args[1] };
    if (args.len >= 3) {
        if (!std.mem.eql(u8, args[2], "password") and !std.mem.eql(u8, args[2], "confirm")) return null;
        options.prompt_type = args[2];
    }
    if (args.len == 4) {
        const seconds = std.fmt.parseInt(u32, args[3], 10) catch return null;
        if (seconds == 0 or seconds > max_timeout_s) return null;
        options.timeout_ms = @as(i64, seconds) * std.time.ms_per_s;
    }
    return options;
}

// Prints the reply and, for a password, whether the secret matched.
fn reportAnswer(io: std.Io, exchange: *secret_exchange.SecretExchange, options: Options) !u8 {
    const reply = received.reply[0..received.reply_len];
    var line_buffer: [reply_capacity + 8]u8 = undefined;
    try say(io, try std.fmt.bufPrint(&line_buffer, "reply {s}\n", .{reply}));
    const said_yes = std.mem.eql(u8, reply, "yes");
    if (!std.mem.eql(u8, options.prompt_type, "password")) return if (said_yes) success_status else mismatch_status;

    var secret = secret_exchange.SecretBuffer{};
    defer secret.clear();
    if (!try exchange.receive(received.wire.slice(), &secret)) {
        try say(io, "no secret\n");
        return mismatch_status;
    }
    if (!std.mem.eql(u8, secret.slice(), options.expected)) {
        try say(io, "secret wrong\n");
        return mismatch_status;
    }
    try say(io, "secret ok\n");
    return if (said_yes) success_status else mismatch_status;
}

fn timedOut(io: std.Io) !u8 {
    try say(io, "timeout\n");
    return timeout_status;
}

fn say(io: std.Io, text: []const u8) !void {
    try std.Io.File.stdout().writeStreamingAll(io, text);
}

// Calls a prompter method whose only argument is our callback path.
fn callWithPath(bus: Bus, member: [:0]const u8) !void {
    const message = try bus.newMethodCall(prompter_name, prompter_path, prompter_interface, member);
    defer message.unref();
    try message.appendObjectPath(callback_path);
    const reply = try bus.call(message);
    reply.unref();
}

// PerformPrompt(o callback, s type, a{sv} props, s exchange).
fn performPrompt(bus: Bus, io: std.Io, exchange: *const secret_exchange.SecretExchange, prompt_type: [:0]const u8) !void {
    const message = try bus.newMethodCall(prompter_name, prompter_path, prompter_interface, "PerformPrompt");
    defer message.unref();
    try message.appendObjectPath(callback_path);
    try message.appendString(prompt_type);
    try message.openContainer(.array, "{sv}");
    try appendTextProp(message, "title", "Unlock Login keyring");
    try appendTextProp(message, "description", "An application wants access to the keyring \"login\", but it is locked");
    try appendTextProp(message, "continue-label", "Unlock");
    try message.closeContainer();
    var wire = secret_exchange.Wire{};
    try exchange.send(io, null, &wire);
    try message.appendString(wire.slice());
    const reply = try bus.call(message);
    reply.unref();
}

fn appendTextProp(message: Message, key: [:0]const u8, value: [:0]const u8) !void {
    try message.openContainer(.dict_entry, "sv");
    try message.appendString(key);
    try message.openContainer(.variant, "s");
    try message.appendString(value);
    try message.closeContainer();
    try message.closeContainer();
}

// Processes the bus until `condition(goal)` holds; false at the deadline.
fn waitFor(bus: Bus, deadline_ms: i64, condition: *const fn (usize) bool, goal: usize) !bool {
    while (true) {
        try bus.process();
        if (condition(goal)) return true;
        const left_ms = deadline_ms - monotonicNowMs();
        if (left_ms <= 0) return false;
        var poll_fds = [_]std.posix.pollfd{.{ .fd = try bus.fd(), .events = try bus.events(), .revents = 0 }};
        _ = try std.posix.poll(&poll_fds, @intCast(left_ms));
    }
}

fn readyCountReached(goal: usize) bool {
    return received.ready_count >= goal;
}

fn doneReached(_: usize) bool {
    return received.done;
}

fn monotonicNowMs() i64 {
    var now: std.os.linux.timespec = undefined;
    // Cannot fail for the monotonic clock with a valid pointer.
    _ = std.os.linux.clock_gettime(.MONOTONIC, &now);
    return now.sec * std.time.ms_per_s + @divTrunc(now.nsec, std.time.ns_per_ms);
}

// PromptReady(s reply, a{sv} props, s exchange).
fn onPromptReady(_: ?*anyopaque, call: Message, _: Message) anyerror!void {
    const reply = try call.readString();
    if (reply.len > reply_capacity) return error.ReplyTooLong;
    @memcpy(received.reply[0..reply.len], reply);
    received.reply_len = reply.len;
    try call.skip("a{sv}");
    const text = try call.readString();
    if (text.len >= secret_exchange.wire_capacity) return error.ExchangeTooLong;
    @memcpy(received.wire.bytes[0..text.len], text);
    received.wire.bytes[text.len] = 0;
    received.wire.len = text.len;
    received.ready_count += 1;
}

fn onPromptDone(_: ?*anyopaque, _: Message, _: Message) anyerror!void {
    received.done = true;
}

const callback_interface: dbus.Interface = .{
    .name = callback_interface_name,
    .methods = &.{
        .{ .name = "PromptReady", .in_signature = "sa{sv}s", .handler = onPromptReady },
        .{ .name = "PromptDone", .handler = onPromptDone },
    },
};

test "options: defaults, type and timeout" {
    const plain = parseOptions(&.{ "tool", "ryoku-test" }).?;
    try std.testing.expectEqualStrings("password", plain.prompt_type);
    try std.testing.expectEqual(@as(i64, default_timeout_s * std.time.ms_per_s), plain.timeout_ms);
    const full = parseOptions(&.{ "tool", "x", "confirm", "30" }).?;
    try std.testing.expectEqualStrings("confirm", full.prompt_type);
    try std.testing.expectEqual(@as(i64, 30_000), full.timeout_ms);
    try std.testing.expect(parseOptions(&.{"tool"}) == null);
    try std.testing.expect(parseOptions(&.{ "tool", "x", "other" }) == null);
    try std.testing.expect(parseOptions(&.{ "tool", "x", "password", "0" }) == null);
}
