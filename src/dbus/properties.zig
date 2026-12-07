// SPDX-License-Identifier: GPL-3.0-or-later
//! Reading an object's D-Bus properties and following their changes: one
//! blocking `GetAll` to learn the start state, then a match on
//! `PropertiesChanged` so nothing is ever polled. Both hand each property to
//! the same `Listener`, so a reader needs one code path for both.

const std = @import("std");
const bus_module = @import("bus.zig");
const message_module = @import("message.zig");
const callbacks = @import("callbacks.zig");

const Bus = bus_module.Bus;
const Message = message_module.Message;

const properties_interface = "org.freedesktop.DBus.Properties";

/// Who gets the properties. The listener must outlive what it is given to.
pub const Listener = struct {
    context: ?*anyopaque,
    /// Called once per property. `value` is positioned on the property's
    /// value (inside its variant): read it with the reader that matches the
    /// type; an unread or mistyped value is skipped by the caller.
    onProperty: *const fn (context: ?*anyopaque, name: []const u8, value: Message) void,
    /// Called after the last property of one reply or one signal, so the
    /// listener can react once to a group of changes.
    onDone: *const fn (context: ?*anyopaque) void,
};

/// Asks `destination` for every property of `interface` on `path` and hands
/// them to `listener`. Blocks up to `bus_module.call_timeout_us`; a missing
/// service answers at once with `error.CallFailed`.
pub fn readAll(
    bus: Bus,
    destination: [:0]const u8,
    path: [:0]const u8,
    interface: [:0]const u8,
    listener: *const Listener,
) !void {
    const request = try bus.newMethodCall(destination, path, properties_interface, "GetAll");
    defer request.unref();
    try request.appendString(interface);
    const reply = try bus.call(request);
    defer reply.unref();
    try deliver(reply, listener);
}

/// Hands `listener` the changed properties of `interface` on `path` of
/// `sender` (a well-known name) whenever `PropertiesChanged` arrives. The
/// caller frees the match with `Match.remove`, before the listener goes.
pub fn watch(
    allocator: std.mem.Allocator,
    bus: Bus,
    sender: []const u8,
    path: []const u8,
    interface: []const u8,
    listener: *const Listener,
) !*callbacks.Match {
    const rule = try std.fmt.allocPrintSentinel(
        allocator,
        "type='signal',sender='{s}',path='{s}',interface='{s}',member='PropertiesChanged',arg0='{s}'",
        .{ sender, path, properties_interface, interface },
        0,
    );
    defer allocator.free(rule);
    return callbacks.addMatch(allocator, bus, rule, onChanged, @constCast(listener));
}

// `PropertiesChanged` carries (interface, changed properties, invalidated
// names). The rule already picked the interface; invalidated names are
// ignored because the services used here send values with their changes.
fn onChanged(context: ?*anyopaque, message: Message) void {
    const listener: *const Listener = @ptrCast(@alignCast(context.?));
    _ = message.readString() catch return;
    deliver(message, listener) catch return;
}

/// Reads an `a{sv}` from `message` and passes each entry to `listener`. For
/// readers that find property maps inside other replies, such as
/// `GetManagedObjects`.
pub fn deliver(message: Message, listener: *const Listener) !void {
    if (!try message.enterContainer(.array, "{sv}")) return;
    while (try message.enterContainer(.dict_entry, "sv")) {
        const name = try message.readString();
        _ = try message.enterContainer(.variant, null);
        listener.onProperty(listener.context, name, message);
        try message.exitContainer();
        try message.exitContainer();
    }
    try message.exitContainer();
    listener.onDone(listener.context);
}

const testing = std.testing;
const test_bus_module = @import("test_bus.zig");
const Interface = @import("interface.zig").Interface;
const ExportedObject = @import("object.zig").ExportedObject;

const test_service = "org.ryoku.PropertiesTest";
const test_path = "/test";
const test_interface = "org.ryoku.Thing";
/// How often the service thread looks at its stop flag.
const service_step_ms = 20;

// Collects what a listener was told.
const Collector = struct {
    percentage: f64 = 0,
    present: bool = false,
    done_count: u32 = 0,

    fn listener(self: *Collector) Listener {
        return .{ .context = self, .onProperty = onProperty, .onDone = onDone };
    }

    fn onProperty(context: ?*anyopaque, name: []const u8, value: Message) void {
        const self: *Collector = @ptrCast(@alignCast(context.?));
        if (std.mem.eql(u8, name, "Percentage")) self.percentage = value.readDouble() catch return;
        if (std.mem.eql(u8, name, "Present")) self.present = value.readBool() catch return;
    }

    fn onDone(context: ?*anyopaque) void {
        const self: *Collector = @ptrCast(@alignCast(context.?));
        self.done_count += 1;
    }

    fn isDone(context: ?*anyopaque) bool {
        const self: *const Collector = @ptrCast(@alignCast(context.?));
        return self.done_count > 0;
    }
};

fn getPercentage(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendDouble(87.5);
}

fn getPresent(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendBool(true);
}

const test_thing: Interface = .{
    .name = test_interface,
    .properties = &.{
        .{ .name = "Percentage", .signature = "d", .get = getPercentage },
        .{ .name = "Present", .signature = "b", .get = getPresent },
    },
};

// Serves `test_thing` on its own connection until told to stop; the blocking
// `readAll` of the test needs someone else to answer while it waits.
fn serveThing(address: [:0]const u8, ready: *std.atomic.Value(bool), stop: *const std.atomic.Value(bool)) void {
    const bus = Bus.openAddress(address) catch return;
    defer bus.close();
    _ = bus.requestName(test_service) catch return;
    const object = ExportedObject.create(testing.allocator, bus, test_path, &test_thing, null) catch return;
    defer object.destroy();
    ready.store(true, .release);
    while (!stop.load(.acquire)) {
        bus.process() catch return;
        var poll_fds = [_]std.posix.pollfd{.{ .fd = bus.fd() catch return, .events = bus.events() catch return, .revents = 0 }};
        _ = std.posix.poll(&poll_fds, service_step_ms) catch return;
    }
}

test "readAll hands over every property of an object" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    var ready = std.atomic.Value(bool).init(false);
    var stop = std.atomic.Value(bool).init(false);
    const service = try std.Thread.spawn(.{}, serveThing, .{ test_bus.address(), &ready, &stop });
    defer service.join();
    defer stop.store(true, .release);
    while (!ready.load(.acquire)) std.Thread.yield() catch {};

    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();
    var collector: Collector = .{};
    const listener = collector.listener();
    try readAll(bus, test_service, test_path, test_interface, &listener);

    try testing.expectEqual(@as(f64, 87.5), collector.percentage);
    try testing.expect(collector.present);
    try testing.expectEqual(@as(u32, 1), collector.done_count);
}

test "readAll on a missing service fails" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();
    var collector: Collector = .{};
    const listener = collector.listener();

    try testing.expectError(error.CallFailed, readAll(bus, "org.ryoku.Nobody", test_path, test_interface, &listener));
    try testing.expectEqual(@as(u32, 0), collector.done_count);
}

test "a PropertiesChanged signal reaches the watcher" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    const emitter = try Bus.openAddress(test_bus.address());
    defer emitter.close();
    _ = try emitter.requestName(test_service);
    const watcher = try Bus.openAddress(test_bus.address());
    defer watcher.close();
    var collector: Collector = .{};
    const listener = collector.listener();
    const match = try watch(testing.allocator, watcher, test_service, test_path, test_interface, &listener);
    defer match.remove();
    // The daemon must know the match before the signal is sent.
    try watcher.process();
    try roundTrip(watcher);

    const signal = try emitter.newSignal(test_path, properties_interface, "PropertiesChanged");
    defer signal.unref();
    try signal.appendString(test_interface);
    try signal.openContainer(.array, "{sv}");
    try signal.openContainer(.dict_entry, "sv");
    try signal.appendString("Percentage");
    try signal.openContainer(.variant, "d");
    try signal.appendDouble(42);
    try signal.closeContainer();
    try signal.closeContainer();
    try signal.closeContainer();
    try signal.appendStringArray(&.{});
    try emitter.send(signal);

    try test_bus_module.pumpUntilCheck(&.{ emitter, watcher }, &collector, Collector.isDone);
    try testing.expectEqual(@as(f64, 42), collector.percentage);
}

// Makes the daemon answer once, which also means it has seen the match.
fn roundTrip(bus: Bus) !void {
    const request = try bus.newMethodCall("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetId");
    defer request.unref();
    const reply = try bus.call(request);
    reply.unref();
}
