// SPDX-License-Identifier: GPL-3.0-or-later
//! One D-Bus message: header fields, and writing or reading its body one
//! value at a time. Wraps `sd_bus_message`; no C type leaves this file except
//! through `Message.handle`, which only other src/dbus/ files use.

const std = @import("std");
const c = @import("dbus_c");
const result = @import("result.zig");

const check = result.check;

/// The container kinds a D-Bus body can hold, by their type character.
pub const Container = enum(u8) {
    array = 'a',
    variant = 'v',
    structure = 'r',
    dict_entry = 'e',
};

/// What `peekType` sees next: the type character and, for containers, the
/// signature of what is inside.
pub const NextType = struct {
    type_char: u8,
    contents: ?[:0]const u8,
};

/// A reference to an sd-bus message. Messages that a function returns are
/// owned by the caller, who calls `unref`. Messages handed to a handler are
/// borrowed and only valid during the call; `ref` keeps one longer.
pub const Message = struct {
    handle: *c.sd_bus_message,

    /// Drops this reference; the message is freed with its last reference.
    pub fn unref(self: Message) void {
        _ = c.sd_bus_message_unref(self.handle);
    }

    /// Takes a new reference, which the caller must `unref`.
    pub fn ref(self: Message) Message {
        _ = c.sd_bus_message_ref(self.handle);
        return self;
    }

    /// Starts the reply to this method call; append results, then send it
    /// unless `expectsReply` is false. The caller unrefs it.
    pub fn newReply(self: Message) !Message {
        var reply: ?*c.sd_bus_message = null;
        _ = try check(c.sd_bus_message_new_method_return(self.handle, &reply));
        return .{ .handle = reply.? };
    }

    /// Starts an error reply to this method call, with the D-Bus error
    /// `name` and a human-readable `text`. The caller sends and unrefs it.
    pub fn newErrorReply(self: Message, name: [:0]const u8, text: [:0]const u8) !Message {
        var bus_error: c.sd_bus_error = .{};
        // Points at the caller's strings; nothing to free.
        _ = c.sd_bus_error_set_const(&bus_error, name.ptr, text.ptr);
        var reply: ?*c.sd_bus_message = null;
        _ = try check(c.sd_bus_message_new_method_error(self.handle, &reply, &bus_error));
        return .{ .handle = reply.? };
    }

    // ---- header ----

    /// False when the caller of this method asked for no reply.
    pub fn expectsReply(self: Message) bool {
        return c.sd_bus_message_get_expect_reply(self.handle) > 0;
    }

    /// The unique bus name of the peer that sent the message.
    pub fn sender(self: Message) ?[:0]const u8 {
        return optionalSpan(c.sd_bus_message_get_sender(self.handle));
    }

    /// The object path the message is about.
    pub fn path(self: Message) ?[:0]const u8 {
        return optionalSpan(c.sd_bus_message_get_path(self.handle));
    }

    /// The interface of the method or signal.
    pub fn interface(self: Message) ?[:0]const u8 {
        return optionalSpan(c.sd_bus_message_get_interface(self.handle));
    }

    /// The method or signal name.
    pub fn member(self: Message) ?[:0]const u8 {
        return optionalSpan(c.sd_bus_message_get_member(self.handle));
    }

    /// For an error reply, the D-Bus error name; `null` for anything else.
    pub fn errorName(self: Message) ?[:0]const u8 {
        const bus_error = c.sd_bus_message_get_error(self.handle);
        if (bus_error == null) return null;
        return optionalSpan(bus_error.*.name);
    }

    /// For an error reply, the error's text; `null` for anything else.
    pub fn errorMessage(self: Message) ?[:0]const u8 {
        const bus_error = c.sd_bus_message_get_error(self.handle);
        if (bus_error == null) return null;
        return optionalSpan(bus_error.*.message);
    }

    /// Whether this is a call of `member` on `interface`.
    pub fn isMethodCall(self: Message, interface_name: [:0]const u8, member_name: [:0]const u8) bool {
        return c.sd_bus_message_is_method_call(self.handle, interface_name.ptr, member_name.ptr) > 0;
    }

    /// Whether the whole body has exactly this signature.
    pub fn hasSignature(self: Message, signature: [:0]const u8) bool {
        return c.sd_bus_message_has_signature(self.handle, signature.ptr) > 0;
    }

    // ---- writing ----

    /// Appends a string (`s`).
    pub fn appendString(self: Message, value: [:0]const u8) !void {
        _ = try check(c.sd_bus_message_append_basic(self.handle, 's', value.ptr));
    }

    /// Appends an object path (`o`).
    pub fn appendObjectPath(self: Message, value: [:0]const u8) !void {
        _ = try check(c.sd_bus_message_append_basic(self.handle, 'o', value.ptr));
    }

    /// Appends a byte (`y`), like NetworkManager's `Strength`.
    pub fn appendByte(self: Message, value: u8) !void {
        _ = try check(c.sd_bus_message_append_basic(self.handle, 'y', &value));
    }

    /// Appends a signed 32-bit integer (`i`).
    pub fn appendInt32(self: Message, value: i32) !void {
        _ = try check(c.sd_bus_message_append_basic(self.handle, 'i', &value));
    }

    /// Appends an unsigned 32-bit integer (`u`).
    pub fn appendUint32(self: Message, value: u32) !void {
        _ = try check(c.sd_bus_message_append_basic(self.handle, 'u', &value));
    }

    /// Appends a signed 64-bit integer (`x`), like UPower's `TimeToEmpty`.
    pub fn appendInt64(self: Message, value: i64) !void {
        _ = try check(c.sd_bus_message_append_basic(self.handle, 'x', &value));
    }

    /// Appends a boolean (`b`). D-Bus booleans travel as 32-bit integers.
    pub fn appendBool(self: Message, value: bool) !void {
        const as_int: c_int = @intFromBool(value);
        _ = try check(c.sd_bus_message_append_basic(self.handle, 'b', &as_int));
    }

    /// Appends a double (`d`).
    pub fn appendDouble(self: Message, value: f64) !void {
        _ = try check(c.sd_bus_message_append_basic(self.handle, 'd', &value));
    }

    /// Appends a byte array (`ay`) in one go.
    pub fn appendBytes(self: Message, bytes: []const u8) !void {
        _ = try check(c.sd_bus_message_append_array(self.handle, 'y', bytes.ptr, bytes.len));
    }

    /// Appends a string array (`as`).
    pub fn appendStringArray(self: Message, values: []const [:0]const u8) !void {
        try self.openContainer(.array, "s");
        for (values) |value| try self.appendString(value);
        try self.closeContainer();
    }

    /// Starts a container; `contents` is the signature inside it, for
    /// example `"s"` for `as` or `"sv"` for a dict entry.
    pub fn openContainer(self: Message, kind: Container, contents: [:0]const u8) !void {
        _ = try check(c.sd_bus_message_open_container(self.handle, @backingInt(kind), contents.ptr));
    }

    /// Ends the container opened last.
    pub fn closeContainer(self: Message) !void {
        _ = try check(c.sd_bus_message_close_container(self.handle));
    }

    // ---- reading ----

    /// Reads a string (`s`). The slice lives as long as the message.
    pub fn readString(self: Message) ![:0]const u8 {
        return (try self.nextString('s')) orelse error.EndOfContainer;
    }

    /// Reads an object path (`o`). The slice lives as long as the message.
    pub fn readObjectPath(self: Message) ![:0]const u8 {
        return (try self.nextString('o')) orelse error.EndOfContainer;
    }

    /// Reads the next string of a string array, or `null` at its end.
    pub fn nextArrayString(self: Message) !?[:0]const u8 {
        return self.nextString('s');
    }

    /// Reads the next object path of an array of them, or `null` at its end.
    pub fn nextArrayObjectPath(self: Message) !?[:0]const u8 {
        return self.nextString('o');
    }

    /// Reads a byte (`y`).
    pub fn readByte(self: Message) !u8 {
        var value: u8 = 0;
        try self.readBasic('y', &value);
        return value;
    }

    /// Reads a signed 32-bit integer (`i`).
    pub fn readInt32(self: Message) !i32 {
        var value: i32 = 0;
        try self.readBasic('i', &value);
        return value;
    }

    /// Reads an unsigned 32-bit integer (`u`).
    pub fn readUint32(self: Message) !u32 {
        var value: u32 = 0;
        try self.readBasic('u', &value);
        return value;
    }

    /// Reads a signed 64-bit integer (`x`), like UPower's `TimeToEmpty`.
    pub fn readInt64(self: Message) !i64 {
        var value: i64 = 0;
        try self.readBasic('x', &value);
        return value;
    }

    /// Reads a double (`d`), like UPower's `Percentage`.
    pub fn readDouble(self: Message) !f64 {
        var value: f64 = 0;
        try self.readBasic('d', &value);
        return value;
    }

    /// Reads a boolean (`b`).
    pub fn readBool(self: Message) !bool {
        var value: c_int = 0;
        try self.readBasic('b', &value);
        return value != 0;
    }

    /// Reads a byte array (`ay`). The slice lives as long as the message.
    pub fn readBytes(self: Message) ![]const u8 {
        var data: ?*const anyopaque = null;
        var size: usize = 0;
        _ = try check(c.sd_bus_message_read_array(self.handle, 'y', &data, &size));
        if (size == 0) return &.{};
        const bytes: [*]const u8 = @ptrCast(data.?);
        return bytes[0..size];
    }

    /// Enters a container. Returns false, entering nothing, when the reader
    /// is at the end of the enclosing array. `contents` may be `null` to take
    /// whatever the next container holds (useful for variants).
    pub fn enterContainer(self: Message, kind: Container, contents: ?[:0]const u8) !bool {
        const contents_ptr: [*c]const u8 = if (contents) |text| text.ptr else null;
        return try check(c.sd_bus_message_enter_container(self.handle, @backingInt(kind), contents_ptr)) > 0;
    }

    /// Leaves the container entered last, skipping anything left unread in it.
    pub fn exitContainer(self: Message) !void {
        // sd-bus refuses to leave a variant or struct that was not read to
        // its end; a NULL signature skips the rest of the container.
        if (try self.peekType() != null) _ = try check(c.sd_bus_message_skip(self.handle, null));
        _ = try check(c.sd_bus_message_exit_container(self.handle));
    }

    /// Looks at the next value without reading it; `null` at the end of the
    /// current container.
    pub fn peekType(self: Message) !?NextType {
        var type_char: u8 = 0;
        var contents: [*c]const u8 = null;
        if (try check(c.sd_bus_message_peek_type(self.handle, &type_char, &contents)) == 0) return null;
        return .{ .type_char = type_char, .contents = optionalSpan(contents) };
    }

    /// Skips values matching `signature`, for example the value of a
    /// property the reader does not want.
    pub fn skip(self: Message, signature: [:0]const u8) !void {
        _ = try check(c.sd_bus_message_skip(self.handle, signature.ptr));
    }

    /// Moves the reader back to the start of the body, so a message just
    /// built can be read back (used by tests).
    pub fn rewind(self: Message) !void {
        _ = try check(c.sd_bus_message_rewind(self.handle, 1));
    }

    fn nextString(self: Message, type_char: u8) !?[:0]const u8 {
        var text: [*c]const u8 = null;
        if (try check(c.sd_bus_message_read_basic(self.handle, type_char, @ptrCast(&text))) == 0) return null;
        return std.mem.span(text);
    }

    fn readBasic(self: Message, type_char: u8, value: *anyopaque) !void {
        if (try check(c.sd_bus_message_read_basic(self.handle, type_char, value)) == 0) {
            return error.EndOfContainer;
        }
    }
};

fn optionalSpan(text: [*c]const u8) ?[:0]const u8 {
    if (text == null) return null;
    return std.mem.span(text);
}

const TestBus = @import("test_bus.zig").TestBus;
const Bus = @import("bus.zig").Bus;

test "values appended to a message read back the same" {
    var test_bus: TestBus = undefined;
    try test_bus.start(std.testing.io);
    defer test_bus.stop(std.testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();

    const message = try bus.newMethodCall(null, "/test", "org.ryoku.Test", "Values");
    defer message.unref();
    try message.appendString("text");
    try message.appendObjectPath("/a/path");
    try message.appendInt32(-5);
    try message.appendUint32(5);
    try message.appendBool(true);
    try message.appendBytes(&.{ 0xff, 0x00, 0x7f });
    try message.appendStringArray(&.{"one"});

    // Reading needs a sealed message; sealing is what sending would do.
    const test_cookie = 1;
    _ = try check(c.sd_bus_message_seal(message.handle, test_cookie, 0));
    try message.rewind();
    try std.testing.expect(message.hasSignature("soiubayas"));
    try std.testing.expectEqualStrings("text", try message.readString());
    try std.testing.expectEqualStrings("/a/path", try message.readObjectPath());
    try std.testing.expectEqual(@as(i32, -5), try message.readInt32());
    try std.testing.expectEqual(@as(u32, 5), try message.readUint32());
    try std.testing.expect(try message.readBool());
    try std.testing.expectEqualSlices(u8, &.{ 0xff, 0x00, 0x7f }, try message.readBytes());
    const next = (try message.peekType()).?;
    try std.testing.expectEqual(@as(u8, 'a'), next.type_char);
    try std.testing.expectEqualStrings("s", next.contents.?);
    try message.skip("as");
    try std.testing.expect(try message.peekType() == null);
}

test "leaving a variant that was not read skips its value" {
    var test_bus: TestBus = undefined;
    try test_bus.start(std.testing.io);
    defer test_bus.stop(std.testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();

    const message = try bus.newMethodCall(null, "/test", "org.ryoku.Test", "Variants");
    defer message.unref();
    try message.openContainer(.variant, "u");
    try message.appendUint32(7);
    try message.closeContainer();
    try message.appendUint32(9);
    const test_cookie = 1;
    _ = try check(c.sd_bus_message_seal(message.handle, test_cookie, 0));
    try message.rewind();

    try std.testing.expect(try message.enterContainer(.variant, null));
    try message.exitContainer();
    try std.testing.expectEqual(@as(u32, 9), try message.readUint32());
}

test "a byte appended to a message reads back the same" {
    var test_bus: TestBus = undefined;
    try test_bus.start(std.testing.io);
    defer test_bus.stop(std.testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();

    const message = try bus.newMethodCall(null, "/test", "org.ryoku.Test", "Byte");
    defer message.unref();
    try message.appendByte(87);
    const test_cookie = 1;
    _ = try check(c.sd_bus_message_seal(message.handle, test_cookie, 0));
    try message.rewind();
    try std.testing.expectEqual(@as(u8, 87), try message.readByte());
}
