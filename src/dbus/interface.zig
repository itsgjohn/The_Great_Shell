// SPDX-License-Identifier: GPL-3.0-or-later
//! Describes a D-Bus interface the shell exports: its methods, properties
//! and signals, with Zig handlers. `object.zig` serves it on a path and
//! `introspect.zig` turns it into introspection XML.

const std = @import("std");
const Message = @import("message.zig").Message;

/// Runs a method. Reads arguments from `call`, appends results to `reply`.
/// An error becomes a D-Bus error reply to the caller, except
/// `error.ReplyLater`: the handler kept a reference to `call` (`Message.ref`)
/// and sends the reply itself later, for answers that wait on the user.
pub const MethodHandler = *const fn (context: ?*anyopaque, call: Message, reply: Message) anyerror!void;

/// Appends a property's current value (inside the variant already opened).
pub const PropertyGetter = *const fn (context: ?*anyopaque, value: Message) anyerror!void;

/// One method: its input and output signatures and its handler.
pub const Method = struct {
    name: [:0]const u8,
    in_signature: [:0]const u8 = "",
    out_signature: [:0]const u8 = "",
    handler: MethodHandler,
};

/// Takes a new property value from a `Properties.Set` call. `value` is
/// positioned on the value, inside its variant.
pub const PropertySetter = *const fn (context: ?*anyopaque, value: Message) anyerror!void;

/// One property. Read-only unless it has a setter.
pub const Property = struct {
    name: [:0]const u8,
    signature: [:0]const u8,
    get: PropertyGetter,
    set: ?PropertySetter = null,
};

/// One signal the object may emit; listed so introspection shows it.
pub const Signal = struct {
    name: [:0]const u8,
    signature: [:0]const u8 = "",
};

/// A whole interface. The slices must outlive the exported object.
pub const Interface = struct {
    name: [:0]const u8,
    methods: []const Method = &.{},
    properties: []const Property = &.{},
    signals: []const Signal = &.{},

    /// The method called `name`, if any.
    pub fn findMethod(self: Interface, name: []const u8) ?*const Method {
        for (self.methods) |*method| {
            if (std.mem.eql(u8, method.name, name)) return method;
        }
        return null;
    }

    /// The property called `name`, if any.
    pub fn findProperty(self: Interface, name: []const u8) ?*const Property {
        for (self.properties) |*property| {
            if (std.mem.eql(u8, property.name, name)) return property;
        }
        return null;
    }
};

/// The length of the first complete type in `signature`: `"a(iiay)s"` gives
/// 7. Used to list one introspection argument per type. Returns 0 for an
/// empty or malformed signature.
pub fn completeTypeLength(signature: []const u8) usize {
    if (signature.len == 0) return 0;
    switch (signature[0]) {
        'a' => {
            const element_length = completeTypeLength(signature[1..]);
            if (element_length == 0) return 0;
            return 1 + element_length;
        },
        '(' => return closedGroupLength(signature, ')'),
        '{' => return closedGroupLength(signature, '}'),
        else => return 1,
    }
}

// A struct or dict entry: the opening bracket, complete types, the closing
// bracket.
fn closedGroupLength(signature: []const u8, closing: u8) usize {
    var length: usize = 1;
    while (length < signature.len) {
        if (signature[length] == closing) return length + 1;
        const inner_length = completeTypeLength(signature[length..]);
        if (inner_length == 0) return 0;
        length += inner_length;
    }
    return 0;
}

test "completeTypeLength splits signatures into whole types" {
    try std.testing.expectEqual(@as(usize, 1), completeTypeLength("ss"));
    try std.testing.expectEqual(@as(usize, 2), completeTypeLength("as"));
    try std.testing.expectEqual(@as(usize, 7), completeTypeLength("a(iiay)s"));
    try std.testing.expectEqual(@as(usize, 5), completeTypeLength("a{sv}"));
    try std.testing.expectEqual(@as(usize, 0), completeTypeLength(""));
    try std.testing.expectEqual(@as(usize, 0), completeTypeLength("(ii"));
}

fn unusedHandler(_: ?*anyopaque, _: Message, _: Message) anyerror!void {}

test "find looks members up by name" {
    const interface: Interface = .{
        .name = "org.example.Test",
        .methods = &.{.{ .name = "Ping", .handler = unusedHandler }},
    };
    try std.testing.expect(interface.findMethod("Ping") != null);
    try std.testing.expect(interface.findMethod("Pong") == null);
    try std.testing.expect(interface.findProperty("Ping") == null);
}
