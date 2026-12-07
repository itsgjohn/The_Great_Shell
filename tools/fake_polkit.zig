// SPDX-License-Identifier: GPL-3.0-or-later
//! `fake-polkit`: plays polkitd for the shell's polkit agent on the system
//! bus that `DBUS_SYSTEM_BUS_ADDRESS` names (a private test bus, never the
//! real one). It owns `org.freedesktop.PolicyKit1`, serves the authority's
//! `RegisterAuthenticationAgent` and `UnregisterAuthenticationAgent`, and
//! once an agent registered calls its `BeginAuthentication` for a test
//! action, one round after another, waiting for each reply. With
//! `--cancel-after-ms` it withdraws each request with
//! `CancelAuthentication` after that long.
//! Prints `registered <session id>` (or `refused` with `--refuse`), then per
//! round `begin <action>` and `reply ok` or `reply error <name>: <text>`,
//! and `unregistered` when the agent leaves.
//! Exit status: 0 after the last round (or the refusal), 2 for bad
//! arguments, 3 when no agent registered or answered in time.
//! Usage: fake-polkit [--refuse] [--rounds N] [--cancel-after-ms N] [--timeout S]

const std = @import("std");
const dbus = @import("dbus");
const Bus = dbus.Bus;
const Message = dbus.Message;

const authority_name = "org.freedesktop.PolicyKit1";
const authority_path = "/org/freedesktop/PolicyKit1/Authority";
const authority_interface_name = "org.freedesktop.PolicyKit1.Authority";
const agent_interface_name = "org.freedesktop.PolicyKit1.AuthenticationAgent";
const failed_error = "org.freedesktop.PolicyKit1.Error.Failed";
const refusal_text = "An authentication agent already exists for the given subject";
const test_action = "org.ryoku.test.action";
const test_message = "Authentication is required to test the Ryoku shell";

const usage_text = "Usage: fake-polkit [--refuse] [--rounds N] [--cancel-after-ms N] [--timeout S]\n";
const success_status = 0;
const usage_status = 2;
const timeout_status = 3;
const default_timeout_s = 30;
const max_timeout_s = 600;
const max_rounds = 100;
const text_capacity = 256;
const line_capacity = 512;

/// The parsed command line.
const Options = struct {
    refuse: bool = false,
    rounds: u32 = 1,
    cancel_after_ms: ?i64 = null,
    timeout_ms: i64 = default_timeout_s * std.time.ms_per_s,
};

/// What the authority has been told, and the reply of the current round.
const State = struct {
    io: std.Io = undefined,
    /// The bus, for replies the handlers send themselves.
    bus: Bus = undefined,
    refuse: bool = false,
    registered: bool = false,
    refused: bool = false,
    agent_name: [text_capacity]u8 = undefined,
    agent_name_len: usize = 0,
    agent_path: [text_capacity]u8 = undefined,
    agent_path_len: usize = 0,
    replied: bool = false,
};
var state = State{};

/// Serves the authority and runs the rounds; see the file comment.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const options = parseOptions(args) orelse {
        try std.Io.File.stderr().writeStreamingAll(init.io, usage_text);
        return usage_status;
    };
    state = .{ .io = init.io, .refuse = options.refuse };

    const bus = try Bus.openSystem();
    defer bus.close();
    state.bus = bus;
    if (try bus.requestName(authority_name) != .owned) return error.NameTaken;
    const object = try dbus.ExportedObject.create(init.gpa, bus, authority_path, &authority_interface, null);
    defer object.destroy();

    const deadline_ms = monotonicNowMs() + options.timeout_ms;
    if (!try waitFor(bus, deadline_ms, agentAnswered)) return timedOut();
    if (state.refused) return success_status;
    for (0..options.rounds) |round| {
        if (!try runRound(bus, init.gpa, round, options, deadline_ms)) return timedOut();
    }
    return success_status;
}

fn parseOptions(args: []const [:0]const u8) ?Options {
    var options = Options{};
    var index: usize = 1;
    while (index < args.len) : (index += 1) {
        const arg = args[index];
        if (std.mem.eql(u8, arg, "--refuse")) {
            options.refuse = true;
            continue;
        }
        if (index + 1 >= args.len) return null;
        index += 1;
        const value = std.fmt.parseInt(u32, args[index], 10) catch return null;
        if (std.mem.eql(u8, arg, "--rounds")) {
            if (value == 0 or value > max_rounds) return null;
            options.rounds = value;
        } else if (std.mem.eql(u8, arg, "--cancel-after-ms")) {
            options.cancel_after_ms = value;
        } else if (std.mem.eql(u8, arg, "--timeout")) {
            if (value == 0 or value > max_timeout_s) return null;
            options.timeout_ms = @as(i64, value) * std.time.ms_per_s;
        } else return null;
    }
    return options;
}

// One BeginAuthentication, with an optional cancel; false on timeout.
fn runRound(bus: Bus, allocator: std.mem.Allocator, round: usize, options: Options, deadline_ms: i64) !bool {
    var cookie_buffer: [text_capacity]u8 = undefined;
    const cookie = try std.fmt.bufPrintSentinel(&cookie_buffer, "ryoku-cookie-{d}", .{round}, 0);
    state.replied = false;
    try beginAuthentication(bus, allocator, cookie, deadline_ms);
    try say("begin {s}\n", .{test_action});
    if (options.cancel_after_ms) |delay_ms| {
        const cancel_at_ms = @min(monotonicNowMs() + delay_ms, deadline_ms);
        if (try waitFor(bus, cancel_at_ms, roundReplied)) return true;
        try cancelAuthentication(bus, cookie);
    }
    return waitFor(bus, deadline_ms, roundReplied);
}

// BeginAuthentication(s action_id, s message, s icon_name, a{ss} details,
// s cookie, a(sa{sv}) identities) for the user running the fake.
fn beginAuthentication(bus: Bus, allocator: std.mem.Allocator, cookie: [:0]const u8, deadline_ms: i64) !void {
    const call = try newAgentCall(bus, "BeginAuthentication");
    defer call.unref();
    try call.appendString(test_action);
    try call.appendString(test_message);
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
    // The reply waits on a person, so allow up to the whole deadline.
    const left_ms: u64 = @intCast(@max(deadline_ms - monotonicNowMs(), 1));
    try dbus.callbacks.callAsyncWithin(allocator, bus, call, left_ms * std.time.us_per_ms, onBeginReply, null);
}

fn cancelAuthentication(bus: Bus, cookie: [:0]const u8) !void {
    const call = try newAgentCall(bus, "CancelAuthentication");
    defer call.unref();
    try call.appendString(cookie);
    try bus.send(call);
    try say("cancel\n", .{});
}

fn newAgentCall(bus: Bus, member: [:0]const u8) !Message {
    var name_buffer: [text_capacity + 1]u8 = undefined;
    const name = try std.fmt.bufPrintSentinel(&name_buffer, "{s}", .{state.agent_name[0..state.agent_name_len]}, 0);
    var path_buffer: [text_capacity + 1]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buffer, "{s}", .{state.agent_path[0..state.agent_path_len]}, 0);
    return bus.newMethodCall(name, path, agent_interface_name, member);
}

fn onBeginReply(_: ?*anyopaque, reply: Message) void {
    state.replied = true;
    const error_name = reply.errorName() orelse {
        say("reply ok\n", .{}) catch {};
        return;
    };
    say("reply error {s}: {s}\n", .{ error_name, reply.errorMessage() orelse "" }) catch {};
}

fn timedOut() !u8 {
    try say("timeout\n", .{});
    return timeout_status;
}

fn say(comptime format: []const u8, values: anytype) !void {
    var buffer: [line_capacity]u8 = undefined;
    const line = try std.fmt.bufPrint(&buffer, format, values);
    try std.Io.File.stdout().writeStreamingAll(state.io, line);
}

// Processes the bus until `condition()` holds; false at the deadline.
fn waitFor(bus: Bus, deadline_ms: i64, condition: *const fn () bool) !bool {
    while (true) {
        try bus.process();
        if (condition()) return true;
        const left_ms = deadline_ms - monotonicNowMs();
        if (left_ms <= 0) return false;
        var poll_fds = [_]std.posix.pollfd{.{ .fd = try bus.fd(), .events = try bus.events(), .revents = 0 }};
        _ = try std.posix.poll(&poll_fds, @intCast(left_ms));
    }
}

fn agentAnswered() bool {
    return state.registered or state.refused;
}

fn roundReplied() bool {
    return state.replied;
}

fn monotonicNowMs() i64 {
    var now: std.os.linux.timespec = undefined;
    // Cannot fail for the monotonic clock with a valid pointer.
    _ = std.os.linux.clock_gettime(.MONOTONIC, &now);
    return now.sec * std.time.ms_per_s + @divTrunc(now.nsec, std.time.ns_per_ms);
}

// RegisterAuthenticationAgent((sa{sv}) subject, s locale, s object_path).
fn onRegister(_: ?*anyopaque, call: Message, _: Message) anyerror!void {
    if (state.refuse) return refuse(call);
    const session_id = try readSessionId(call);
    _ = try call.readString(); // the locale
    const path = try call.readString();
    const sender = call.sender() orelse return error.InvalidArgs;
    if (path.len > text_capacity or sender.len > text_capacity) return error.InvalidArgs;
    @memcpy(state.agent_path[0..path.len], path);
    state.agent_path_len = path.len;
    @memcpy(state.agent_name[0..sender.len], sender);
    state.agent_name_len = sender.len;
    state.registered = true;
    try say("registered {s}\n", .{session_id});
}

// Answers as polkitd does when the session already has an agent.
fn refuse(call: Message) !void {
    state.refused = true;
    const reply = try call.newErrorReply(failed_error, refusal_text);
    defer reply.unref();
    try state.bus.send(reply);
    try say("refused\n", .{});
    return error.ReplyLater;
}

// The `session-id` of a `unix-session` subject.
fn readSessionId(call: Message) ![]const u8 {
    if (!try call.enterContainer(.structure, "sa{sv}")) return error.InvalidArgs;
    if (!std.mem.eql(u8, try call.readString(), "unix-session")) return error.InvalidArgs;
    if (!try call.enterContainer(.array, "{sv}")) return error.InvalidArgs;
    var session_id: []const u8 = "";
    while (try call.enterContainer(.dict_entry, "sv")) {
        const key = try call.readString();
        if (std.mem.eql(u8, key, "session-id") and try call.enterContainer(.variant, "s")) {
            session_id = try call.readString();
            try call.exitContainer();
        }
        try call.exitContainer();
    }
    try call.exitContainer();
    try call.exitContainer();
    return session_id;
}

fn onUnregister(_: ?*anyopaque, _: Message, _: Message) anyerror!void {
    try say("unregistered\n", .{});
}

const authority_interface: dbus.Interface = .{
    .name = authority_interface_name,
    .methods = &.{
        .{ .name = "RegisterAuthenticationAgent", .in_signature = "(sa{sv})ss", .handler = onRegister },
        .{ .name = "UnregisterAuthenticationAgent", .in_signature = "(sa{sv})s", .handler = onUnregister },
    },
};

test "options: defaults, rounds, cancel and timeout" {
    const plain = parseOptions(&.{"tool"}).?;
    try std.testing.expect(!plain.refuse);
    try std.testing.expectEqual(@as(u32, 1), plain.rounds);
    try std.testing.expect(plain.cancel_after_ms == null);
    const full = parseOptions(&.{ "tool", "--refuse", "--rounds", "3", "--cancel-after-ms", "500", "--timeout", "20" }).?;
    try std.testing.expect(full.refuse);
    try std.testing.expectEqual(@as(u32, 3), full.rounds);
    try std.testing.expectEqual(@as(?i64, 500), full.cancel_after_ms);
    try std.testing.expectEqual(@as(i64, 20_000), full.timeout_ms);
    try std.testing.expect(parseOptions(&.{ "tool", "--rounds" }) == null);
    try std.testing.expect(parseOptions(&.{ "tool", "--rounds", "0" }) == null);
    try std.testing.expect(parseOptions(&.{ "tool", "--other", "1" }) == null);
}
