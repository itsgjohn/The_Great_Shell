// SPDX-License-Identifier: GPL-3.0-or-later
//! Things the bus calls back later, from `Bus.process`: signal matches and
//! replies to non-blocking method calls. Handlers get a plain `Message` and
//! the context pointer they were registered with.

const std = @import("std");
const c = @import("dbus_c");
const result = @import("result.zig");
const bus_module = @import("bus.zig");
const message_module = @import("message.zig");

const Bus = bus_module.Bus;
const Message = message_module.Message;
const check = result.check;

/// Called with a borrowed message: a matched signal or a method reply. A
/// reply may be an error; see `Message.errorName`.
pub const MessageHandler = *const fn (context: ?*anyopaque, message: Message) void;

/// A registered signal match. Lives until `remove`.
pub const Match = struct {
    allocator: std.mem.Allocator,
    slot: *c.sd_bus_slot,
    handler: MessageHandler,
    context: ?*anyopaque,

    /// Stops the match and frees it.
    pub fn remove(self: *Match) void {
        _ = c.sd_bus_slot_unref(self.slot);
        self.allocator.destroy(self);
    }
};

/// Calls `handler` for every message matching `rule`, a D-Bus match rule
/// such as `type='signal',interface='org.example.Foo'`. The caller frees the
/// result with `Match.remove`.
pub fn addMatch(
    allocator: std.mem.Allocator,
    bus: Bus,
    rule: [:0]const u8,
    handler: MessageHandler,
    context: ?*anyopaque,
) !*Match {
    const match = try allocator.create(Match);
    errdefer allocator.destroy(match);
    match.* = .{ .allocator = allocator, .slot = undefined, .handler = handler, .context = context };

    var slot: ?*c.sd_bus_slot = null;
    _ = try check(c.sd_bus_add_match(bus.handle, &slot, rule.ptr, onMatch, match));
    match.slot = slot.?;
    return match;
}

fn onMatch(raw_message: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const match: *Match = @ptrCast(@alignCast(userdata.?));
    match.handler(match.context, .{ .handle = raw_message.? });
    // Zero lets other matches see the same message.
    return 0;
}

// Owned by the bus once the call is sent; freed by `freePendingCall` when
// the reply has been handled or the bus closes first.
const PendingCall = struct {
    allocator: std.mem.Allocator,
    handler: MessageHandler,
    context: ?*anyopaque,
};

/// Sends a method call and returns at once; `handler` gets the reply (or a
/// timeout error reply) from a later `Bus.process`. If the bus closes first,
/// the handler is never called. The caller still unrefs `message`.
pub fn callAsync(
    allocator: std.mem.Allocator,
    bus: Bus,
    message: Message,
    handler: MessageHandler,
    context: ?*anyopaque,
) !void {
    return callAsyncWithin(allocator, bus, message, bus_module.call_timeout_us, handler, context);
}

/// Like `callAsync`, but waits up to `timeout_us` for the reply, for calls
/// that wait on a person (such as an authentication prompt).
pub fn callAsyncWithin(
    allocator: std.mem.Allocator,
    bus: Bus,
    message: Message,
    timeout_us: u64,
    handler: MessageHandler,
    context: ?*anyopaque,
) !void {
    const pending = try allocator.create(PendingCall);
    errdefer allocator.destroy(pending);
    pending.* = .{ .allocator = allocator, .handler = handler, .context = context };

    var slot: ?*c.sd_bus_slot = null;
    _ = try check(c.sd_bus_call_async(bus.handle, &slot, message.handle, onReply, pending, timeout_us));
    // From here the slot owns `pending`; a floating slot belongs to the bus,
    // so dropping our reference does not cancel the call.
    _ = c.sd_bus_slot_set_destroy_callback(slot, freePendingCall);
    _ = c.sd_bus_slot_set_floating(slot, 1);
    _ = c.sd_bus_slot_unref(slot);
}

fn onReply(raw_message: ?*c.sd_bus_message, userdata: ?*anyopaque, _: [*c]c.sd_bus_error) callconv(.c) c_int {
    const pending: *PendingCall = @ptrCast(@alignCast(userdata.?));
    pending.handler(pending.context, .{ .handle = raw_message.? });
    return 0;
}

fn freePendingCall(userdata: ?*anyopaque) callconv(.c) void {
    const pending: *PendingCall = @ptrCast(@alignCast(userdata.?));
    pending.allocator.destroy(pending);
}

const test_bus_module = @import("test_bus.zig");

const IdReply = struct {
    id_len: usize = 0,
    done: bool = false,

    fn handle(context: ?*anyopaque, reply: Message) void {
        const self: *IdReply = @ptrCast(@alignCast(context.?));
        self.done = true;
        const id = reply.readString() catch return;
        self.id_len = id.len;
    }
};

test "an async call delivers its reply through process" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(std.testing.io);
    defer test_bus.stop(std.testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();

    const request = try bus.newMethodCall("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetId");
    defer request.unref();
    var reply: IdReply = .{};
    try callAsync(std.testing.allocator, bus, request, IdReply.handle, &reply);
    try test_bus_module.pumpUntil(&.{bus}, &reply.done);
    try std.testing.expectEqual(@as(usize, 32), reply.id_len);
}

test "a call still pending when the bus closes frees its state" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(std.testing.io);
    defer test_bus.stop(std.testing.io);
    const bus = try Bus.openAddress(test_bus.address());

    const request = try bus.newMethodCall("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetId");
    defer request.unref();
    var reply: IdReply = .{};
    try callAsync(std.testing.allocator, bus, request, IdReply.handle, &reply);
    // The testing allocator fails the test if the pending call leaks.
    bus.close();
}
