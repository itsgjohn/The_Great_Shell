// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests for `object.zig` and the signal matches in `callbacks.zig`: one
//! connection exports a test object on a private bus, a second one calls it,
//! reads its properties and listens to its signals.

const std = @import("std");
const Bus = @import("bus.zig").Bus;
const Message = @import("message.zig").Message;
const Interface = @import("interface.zig").Interface;
const ExportedObject = @import("object.zig").ExportedObject;
const callbacks = @import("callbacks.zig");
const test_bus_module = @import("test_bus.zig");

const service_path = "/org/ryoku/Test";
const interface_name = "org.ryoku.Test";
const pixmap_bytes = [_]u8{ 1, 2, 3, 4, 5, 6, 7, 8 };
const pixmap_width = 2;
const pixmap_height = 1;
const level_value = -3;

// The object the server exports; property getters read its fields so the
// tests can see values change.
const TestObject = struct {
    count: u32 = 7,
    /// The call `Later` keeps to answer afterwards.
    kept: ?Message = null,

    fn fromContext(context: ?*anyopaque) *TestObject {
        return @ptrCast(@alignCast(context.?));
    }

    fn echo(_: ?*anyopaque, call: Message, reply: Message) anyerror!void {
        try reply.appendString(try call.readString());
    }

    fn later(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
        fromContext(context).kept = call.ref();
        return error.ReplyLater;
    }

    fn hasKeptCall(context: ?*anyopaque) bool {
        return fromContext(context).kept != null;
    }

    fn getCount(context: ?*anyopaque, value: Message) anyerror!void {
        try value.appendUint32(fromContext(context).count);
    }

    fn ping(_: ?*anyopaque, _: Message, reply: Message) anyerror!void {
        try reply.appendString("pong");
    }

    fn setCount(context: ?*anyopaque, value: Message) anyerror!void {
        fromContext(context).count = try value.readUint32();
    }

    fn getNames(_: ?*anyopaque, value: Message) anyerror!void {
        try value.appendStringArray(&.{ "first", "second" });
    }

    fn getPixmap(_: ?*anyopaque, value: Message) anyerror!void {
        try value.openContainer(.array, "(iiay)");
        try value.openContainer(.structure, "iiay");
        try value.appendInt32(pixmap_width);
        try value.appendInt32(pixmap_height);
        try value.appendBytes(&pixmap_bytes);
        try value.closeContainer();
        try value.closeContainer();
    }

    fn getActive(_: ?*anyopaque, value: Message) anyerror!void {
        try value.appendBool(true);
    }

    fn getMenu(_: ?*anyopaque, value: Message) anyerror!void {
        try value.appendObjectPath("/Menu");
    }

    fn getLevel(_: ?*anyopaque, value: Message) anyerror!void {
        try value.appendInt32(level_value);
    }
};

const test_interface: Interface = .{
    .name = interface_name,
    .methods = &.{
        .{ .name = "Echo", .in_signature = "s", .out_signature = "s", .handler = TestObject.echo },
        .{ .name = "Ping", .out_signature = "s", .handler = TestObject.ping },
        .{ .name = "Later", .handler = TestObject.later },
    },
    .properties = &.{
        .{ .name = "Count", .signature = "u", .get = TestObject.getCount, .set = TestObject.setCount },
        .{ .name = "Names", .signature = "as", .get = TestObject.getNames },
        .{ .name = "Pixmap", .signature = "a(iiay)", .get = TestObject.getPixmap },
        .{ .name = "Active", .signature = "b", .get = TestObject.getActive },
        .{ .name = "Menu", .signature = "o", .get = TestObject.getMenu },
        .{ .name = "Level", .signature = "i", .get = TestObject.getLevel },
    },
    .signals = &.{.{ .name = "Changed", .signature = "s" }},
};

// Keeps a reference to the first message a handler receives.
const Captured = struct {
    message: ?Message = null,
    done: bool = false,

    fn handle(context: ?*anyopaque, message: Message) void {
        const self: *Captured = @ptrCast(@alignCast(context.?));
        if (self.done) return;
        self.message = message.ref();
        self.done = true;
    }

    fn release(self: *Captured) void {
        if (self.message) |message| message.unref();
    }
};

// A private bus with a server exporting `test_interface` and a client.
const Fixture = struct {
    test_bus: test_bus_module.TestBus,
    server: Bus,
    client: Bus,
    object_state: TestObject,
    object: *ExportedObject,

    fn start(self: *Fixture) !void {
        try self.test_bus.start(std.testing.io);
        errdefer self.test_bus.stop(std.testing.io);
        self.server = try Bus.openAddress(self.test_bus.address());
        errdefer self.server.close();
        self.client = try Bus.openAddress(self.test_bus.address());
        errdefer self.client.close();
        self.object_state = .{};
        self.object = try ExportedObject.create(std.testing.allocator, self.server, service_path, &test_interface, &self.object_state);
    }

    fn stop(self: *Fixture) void {
        self.object.destroy();
        self.client.close();
        self.server.close();
        self.test_bus.stop(std.testing.io);
    }

    // Calls `member` on the server from the client and waits for the reply,
    // which the caller releases.
    fn callServer(self: *Fixture, interface: [:0]const u8, member: [:0]const u8, args: []const [:0]const u8, captured: *Captured) !Message {
        const request = try self.client.newMethodCall(try self.server.uniqueName(), service_path, interface, member);
        defer request.unref();
        for (args) |arg| try request.appendString(arg);
        try callbacks.callAsync(std.testing.allocator, self.client, request, Captured.handle, captured);
        try test_bus_module.pumpUntil(&.{ self.server, self.client }, &captured.done);
        return captured.message.?;
    }
};

test "a method exported on one connection is called from another" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    var captured: Captured = .{};
    defer captured.release();

    const reply = try fixture.callServer(interface_name, "Echo", &.{"hello"}, &captured);
    try std.testing.expect(reply.errorName() == null);
    try std.testing.expectEqualStrings("hello", try reply.readString());
}

test "a handler can keep the call and answer it later with an error" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    var captured: Captured = .{};
    defer captured.release();

    const request = try fixture.client.newMethodCall(try fixture.server.uniqueName(), service_path, interface_name, "Later");
    defer request.unref();
    try callbacks.callAsync(std.testing.allocator, fixture.client, request, Captured.handle, &captured);
    try test_bus_module.pumpUntilCheck(&.{ fixture.server, fixture.client }, &fixture.object_state, TestObject.hasKeptCall);
    try std.testing.expect(!captured.done);

    const kept = fixture.object_state.kept.?;
    defer kept.unref();
    const reply = try kept.newErrorReply("org.ryoku.Error.Test", "not now");
    defer reply.unref();
    try fixture.server.send(reply);
    try test_bus_module.pumpUntil(&.{ fixture.server, fixture.client }, &captured.done);
    try std.testing.expectEqualStrings("org.ryoku.Error.Test", captured.message.?.errorName().?);
    try std.testing.expectEqualStrings("not now", captured.message.?.errorMessage().?);
}

test "a method without arguments can be called" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    var captured: Captured = .{};
    defer captured.release();

    const reply = try fixture.callServer(interface_name, "Ping", &.{}, &captured);
    try std.testing.expect(reply.errorName() == null);
    try std.testing.expectEqualStrings("pong", try reply.readString());
}

test "Properties.Get reads the current value" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    fixture.object_state.count = 9;
    var captured: Captured = .{};
    defer captured.release();

    const reply = try fixture.callServer("org.freedesktop.DBus.Properties", "Get", &.{ interface_name, "Count" }, &captured);
    try std.testing.expect(try reply.enterContainer(.variant, "u"));
    try std.testing.expectEqual(@as(u32, 9), try reply.readUint32());
}

test "Properties.Set changes a writable property and refuses a read-only one" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();

    var writable: Captured = .{};
    defer writable.release();
    try callSet(&fixture, "Count", "u", 12, &writable);
    try std.testing.expect(writable.message.?.errorName() == null);
    try std.testing.expectEqual(@as(u32, 12), fixture.object_state.count);

    var read_only: Captured = .{};
    defer read_only.release();
    try callSet(&fixture, "Level", "u", 1, &read_only);
    try std.testing.expectEqualStrings("org.freedesktop.DBus.Error.PropertyReadOnly", read_only.message.?.errorName().?);
}

// Calls `Properties.Set` on the test object with an unsigned value.
fn callSet(fixture: *Fixture, name: [:0]const u8, comptime signature: [:0]const u8, value: u32, captured: *Captured) !void {
    const request = try fixture.client.newMethodCall(try fixture.server.uniqueName(), service_path, "org.freedesktop.DBus.Properties", "Set");
    defer request.unref();
    try request.appendString(interface_name);
    try request.appendString(name);
    try request.openContainer(.variant, signature);
    try request.appendUint32(value);
    try request.closeContainer();
    try callbacks.callAsync(std.testing.allocator, fixture.client, request, Captured.handle, captured);
    try test_bus_module.pumpUntil(&.{ fixture.server, fixture.client }, &captured.done);
}

test "Properties.GetAll returns every property with its type" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    var captured: Captured = .{};
    defer captured.release();

    const reply = try fixture.callServer("org.freedesktop.DBus.Properties", "GetAll", &.{interface_name}, &captured);
    try std.testing.expect(try reply.enterContainer(.array, "{sv}"));
    var seen: usize = 0;
    while (try reply.enterContainer(.dict_entry, "sv")) {
        const name = try reply.readString();
        try std.testing.expect(try reply.enterContainer(.variant, null));
        try expectPropertyValue(name, reply);
        try reply.exitContainer();
        try reply.exitContainer();
        seen += 1;
    }
    try reply.exitContainer();
    try std.testing.expectEqual(test_interface.properties.len, seen);
}

fn expectPropertyValue(name: []const u8, value: Message) !void {
    if (std.mem.eql(u8, name, "Count")) return std.testing.expectEqual(@as(u32, 7), try value.readUint32());
    if (std.mem.eql(u8, name, "Active")) return std.testing.expect(try value.readBool());
    if (std.mem.eql(u8, name, "Menu")) return std.testing.expectEqualStrings("/Menu", try value.readObjectPath());
    if (std.mem.eql(u8, name, "Level")) return std.testing.expectEqual(@as(i32, level_value), try value.readInt32());
    if (std.mem.eql(u8, name, "Names")) return expectNames(value);
    if (std.mem.eql(u8, name, "Pixmap")) return expectPixmap(value);
    return error.UnexpectedProperty;
}

fn expectNames(value: Message) !void {
    try std.testing.expect(try value.enterContainer(.array, "s"));
    try std.testing.expectEqualStrings("first", (try value.nextArrayString()).?);
    try std.testing.expectEqualStrings("second", (try value.nextArrayString()).?);
    try std.testing.expect(try value.nextArrayString() == null);
    try value.exitContainer();
}

fn expectPixmap(value: Message) !void {
    try std.testing.expect(try value.enterContainer(.array, "(iiay)"));
    try std.testing.expect(try value.enterContainer(.structure, "iiay"));
    try std.testing.expectEqual(@as(i32, pixmap_width), try value.readInt32());
    try std.testing.expectEqual(@as(i32, pixmap_height), try value.readInt32());
    try std.testing.expectEqualSlices(u8, &pixmap_bytes, try value.readBytes());
    try value.exitContainer();
    try std.testing.expect(!try value.enterContainer(.structure, "iiay"));
    try value.exitContainer();
}

test "unknown properties and methods get error replies" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();

    var property_reply: Captured = .{};
    defer property_reply.release();
    const bad_property = try fixture.callServer("org.freedesktop.DBus.Properties", "Get", &.{ interface_name, "Nope" }, &property_reply);
    try std.testing.expectEqualStrings("org.freedesktop.DBus.Error.UnknownProperty", bad_property.errorName().?);

    var method_reply: Captured = .{};
    defer method_reply.release();
    const bad_method = try fixture.callServer(interface_name, "Nope", &.{}, &method_reply);
    try std.testing.expect(bad_method.errorName() != null);
}

test "Introspect describes the exported interface" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    var captured: Captured = .{};
    defer captured.release();

    const reply = try fixture.callServer("org.freedesktop.DBus.Introspectable", "Introspect", &.{}, &captured);
    const xml = try reply.readString();
    try std.testing.expect(std.mem.indexOf(u8, xml, "<interface name=\"org.ryoku.Test\">") != null);
}

test "a signal emitted by the object reaches a match on another connection" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    var captured: Captured = .{};
    defer captured.release();

    const match = try callbacks.addMatch(
        std.testing.allocator,
        fixture.client,
        "type='signal',interface='org.ryoku.Test',member='Changed'",
        Captured.handle,
        &captured,
    );
    defer match.remove();

    const signal = try fixture.object.newSignal("Changed");
    defer signal.unref();
    try signal.appendString("new value");
    try fixture.server.send(signal);
    try test_bus_module.pumpUntil(&.{ fixture.server, fixture.client }, &captured.done);

    const received = captured.message.?;
    try std.testing.expectEqualStrings(try fixture.server.uniqueName(), received.sender().?);
    try std.testing.expectEqualStrings(service_path, received.path().?);
    try std.testing.expectEqualStrings("new value", try received.readString());
}
