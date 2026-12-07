// SPDX-License-Identifier: GPL-3.0-or-later
//! Serves one `Interface` on an object path: routes its method calls to the
//! Zig handlers and answers `Properties.Get/GetAll` and `Introspect` for it.
//! Uses a plain sd-bus object callback rather than sd-bus vtables, whose C
//! bitfield layout does not translate to Zig.

const std = @import("std");
const c = @import("dbus_c");
const bus_module = @import("bus.zig");
const message_module = @import("message.zig");
const interface_module = @import("interface.zig");
const introspect = @import("introspect.zig");
const result = @import("result.zig");

const Bus = bus_module.Bus;
const Message = message_module.Message;
const Interface = interface_module.Interface;
const check = result.check;
const log = std.log.scoped(.dbus);

const properties_interface = "org.freedesktop.DBus.Properties";
const introspectable_interface = "org.freedesktop.DBus.Introspectable";

/// An interface served on a path until `destroy`.
pub const ExportedObject = struct {
    allocator: std.mem.Allocator,
    bus: Bus,
    path: [:0]u8,
    interface: *const Interface,
    context: ?*anyopaque,
    slot: *c.sd_bus_slot,

    /// Serves `interface` on `path`. Handlers get `context`. `interface`
    /// and `context` must outlive the object. Free with `destroy`.
    pub fn create(
        allocator: std.mem.Allocator,
        bus: Bus,
        path: [:0]const u8,
        interface: *const Interface,
        context: ?*anyopaque,
    ) !*ExportedObject {
        const object = try allocator.create(ExportedObject);
        errdefer allocator.destroy(object);
        const path_copy = try allocator.dupeSentinel(u8, path, 0);
        errdefer allocator.free(path_copy);
        object.* = .{
            .allocator = allocator,
            .bus = bus,
            .path = path_copy,
            .interface = interface,
            .context = context,
            .slot = undefined,
        };
        var slot: ?*c.sd_bus_slot = null;
        _ = try check(c.sd_bus_add_object(bus.handle, &slot, path.ptr, onMessage, object));
        object.slot = slot.?;
        return object;
    }

    /// Stops serving the path and frees the object.
    pub fn destroy(self: *ExportedObject) void {
        _ = c.sd_bus_slot_unref(self.slot);
        self.allocator.free(self.path);
        self.allocator.destroy(self);
    }

    /// Starts a signal `name` from this object; append its arguments, then
    /// `Bus.send` it. The caller unrefs it.
    pub fn newSignal(self: *const ExportedObject, name: [:0]const u8) !Message {
        return self.bus.newSignal(self.path, self.interface.name, name);
    }

    // True when the call was ours and is answered; false lets sd-bus reply
    // with its own "unknown method" error.
    fn dispatch(self: *ExportedObject, call: Message) !bool {
        if (call.isMethodCall(introspectable_interface, "Introspect")) return self.answer(call, replyIntrospect);
        if (call.isMethodCall(properties_interface, "Get")) return self.answer(call, replyGet);
        if (call.isMethodCall(properties_interface, "GetAll")) return self.answer(call, replyGetAll);
        if (call.isMethodCall(properties_interface, "Set")) return self.answer(call, replySet);

        const member = call.member() orelse return false;
        if (!call.isMethodCall(self.interface.name, member)) return false;
        const method = self.interface.findMethod(member) orelse return false;
        // sd-bus does not match the empty signature of a call without a body.
        if (method.in_signature.len > 0 and !call.hasSignature(method.in_signature)) return error.InvalidArgs;
        const reply = try call.newReply();
        defer reply.unref();
        method.handler(self.context, call, reply) catch |err| {
            // The handler answers later from its own reference to the call.
            if (err == error.ReplyLater) return true;
            return err;
        };
        try self.sendReply(call, reply);
        return true;
    }

    fn answer(self: *ExportedObject, call: Message, fill: *const fn (*ExportedObject, Message, Message) anyerror!void) !bool {
        const reply = try call.newReply();
        defer reply.unref();
        try fill(self, call, reply);
        try self.sendReply(call, reply);
        return true;
    }

    fn sendReply(self: *ExportedObject, call: Message, reply: Message) !void {
        if (!call.expectsReply()) return;
        try self.bus.send(reply);
    }

    fn replyIntrospect(self: *ExportedObject, _: Message, reply: Message) !void {
        var xml: std.Io.Writer.Allocating = .init(self.allocator);
        defer xml.deinit();
        try introspect.writeDocument(&xml.writer, self.interface.*);
        const text = try xml.toOwnedSliceSentinel(0);
        defer self.allocator.free(text);
        try reply.appendString(text);
    }

    fn replyGet(self: *ExportedObject, call: Message, reply: Message) !void {
        try self.expectOurInterface(try call.readString());
        const property = self.interface.findProperty(try call.readString()) orelse return error.UnknownProperty;
        try self.appendPropertyValue(property, reply);
    }

    fn replyGetAll(self: *ExportedObject, call: Message, reply: Message) !void {
        const interface_name = try call.readString();
        // An empty name asks for every interface, which here is just ours.
        if (interface_name.len > 0) try self.expectOurInterface(interface_name);
        try reply.openContainer(.array, "{sv}");
        for (self.interface.properties) |*property| {
            try reply.openContainer(.dict_entry, "sv");
            try reply.appendString(property.name);
            try self.appendPropertyValue(property, reply);
            try reply.closeContainer();
        }
        try reply.closeContainer();
    }

    fn replySet(self: *ExportedObject, call: Message, _: Message) !void {
        try self.expectOurInterface(try call.readString());
        const property = self.interface.findProperty(try call.readString()) orelse return error.UnknownProperty;
        const setter = property.set orelse return error.PropertyReadOnly;
        if (!try call.enterContainer(.variant, property.signature)) return error.InvalidArgs;
        try setter(self.context, call);
        try call.exitContainer();
    }

    fn appendPropertyValue(self: *ExportedObject, property: *const interface_module.Property, reply: Message) !void {
        try reply.openContainer(.variant, property.signature);
        try property.get(self.context, reply);
        try reply.closeContainer();
    }

    fn expectOurInterface(self: *ExportedObject, interface_name: []const u8) !void {
        if (!std.mem.eql(u8, interface_name, self.interface.name)) return error.UnknownInterface;
    }
};

fn onMessage(raw_message: ?*c.sd_bus_message, userdata: ?*anyopaque, reply_error: [*c]c.sd_bus_error) callconv(.c) c_int {
    const object: *ExportedObject = @ptrCast(@alignCast(userdata.?));
    const call: Message = .{ .handle = raw_message.? };
    const handled = object.dispatch(call) catch |err| {
        // The caller gets the error as a D-Bus error reply; this is where it
        // is handled, so log it here.
        log.debug("{s} on {s} failed: {s}", .{ call.member() orelse "?", object.path, @errorName(err) });
        return c.sd_bus_error_set(reply_error, errorNameFor(err).ptr, @errorName(err).ptr);
    };
    return @intFromBool(handled);
}

fn errorNameFor(err: anyerror) [:0]const u8 {
    return switch (err) {
        error.UnknownInterface => "org.freedesktop.DBus.Error.UnknownInterface",
        error.UnknownProperty => "org.freedesktop.DBus.Error.UnknownProperty",
        error.PropertyReadOnly => "org.freedesktop.DBus.Error.PropertyReadOnly",
        error.InvalidArgs => "org.freedesktop.DBus.Error.InvalidArgs",
        else => "org.freedesktop.DBus.Error.Failed",
    };
}

test "errorNameFor maps known errors to standard D-Bus names" {
    try std.testing.expectEqualStrings("org.freedesktop.DBus.Error.UnknownProperty", errorNameFor(error.UnknownProperty));
    try std.testing.expectEqualStrings("org.freedesktop.DBus.Error.Failed", errorNameFor(error.OutOfMemory));
}
