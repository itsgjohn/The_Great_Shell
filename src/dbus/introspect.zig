// SPDX-License-Identifier: GPL-3.0-or-later
//! Writes the introspection XML for an exported interface. Some clients
//! (Qt's D-Bus interfaces, debugging tools) ask for it before calling.

const std = @import("std");
const interface_module = @import("interface.zig");

const Interface = interface_module.Interface;
const Message = @import("message.zig").Message;
const Writer = std.Io.Writer;

const document_head =
    \\<!DOCTYPE node PUBLIC "-//freedesktop//DTD D-BUS Object Introspection 1.0//EN"
    \\ "http://www.freedesktop.org/standards/dbus/1.0/introspect.dtd">
    \\<node>
    \\ <interface name="org.freedesktop.DBus.Introspectable">
    \\  <method name="Introspect"><arg type="s" direction="out"/></method>
    \\ </interface>
    \\ <interface name="org.freedesktop.DBus.Properties">
    \\  <method name="Get"><arg type="s" direction="in"/><arg type="s" direction="in"/><arg type="v" direction="out"/></method>
    \\  <method name="GetAll"><arg type="s" direction="in"/><arg type="a{sv}" direction="out"/></method>
    \\ </interface>
    \\
;

/// Writes the whole document for an object serving `interface`.
pub fn writeDocument(writer: *Writer, interface: Interface) Writer.Error!void {
    try writer.writeAll(document_head);
    try writer.print(" <interface name=\"{s}\">\n", .{interface.name});
    for (interface.methods) |method| {
        try writer.print("  <method name=\"{s}\">", .{method.name});
        try writeArgs(writer, method.in_signature, "in");
        try writeArgs(writer, method.out_signature, "out");
        try writer.writeAll("</method>\n");
    }
    for (interface.properties) |property| {
        try writer.print("  <property name=\"{s}\" type=\"{s}\" access=\"read\"/>\n", .{ property.name, property.signature });
    }
    for (interface.signals) |signal| {
        try writer.print("  <signal name=\"{s}\">", .{signal.name});
        try writeArgs(writer, signal.signature, null);
        try writer.writeAll("</signal>\n");
    }
    try writer.writeAll(" </interface>\n</node>\n");
}

// One `<arg>` per complete type in `signature`. Signal args have no
// direction.
fn writeArgs(writer: *Writer, signature: []const u8, direction: ?[]const u8) Writer.Error!void {
    var rest = signature;
    while (rest.len > 0) {
        const length = interface_module.completeTypeLength(rest);
        if (length == 0) return;
        try writer.print("<arg type=\"{s}\"", .{rest[0..length]});
        if (direction) |text| try writer.print(" direction=\"{s}\"", .{text});
        try writer.writeAll("/>");
        rest = rest[length..];
    }
}

fn unusedHandler(_: ?*anyopaque, _: Message, _: Message) anyerror!void {}

fn unusedGetter(_: ?*anyopaque, _: Message) anyerror!void {}

test "writeDocument lists methods, properties and signals" {
    const interface: Interface = .{
        .name = "org.example.Test",
        .methods = &.{.{ .name = "Scroll", .in_signature = "is", .handler = unusedHandler }},
        .properties = &.{.{ .name = "IconPixmap", .signature = "a(iiay)", .get = unusedGetter }},
        .signals = &.{.{ .name = "NewIcon" }},
    };
    var buffer: [2048]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try writeDocument(&writer, interface);
    const xml = writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, xml, "<interface name=\"org.example.Test\">") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "<method name=\"Scroll\"><arg type=\"i\" direction=\"in\"/><arg type=\"s\" direction=\"in\"/></method>") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "<property name=\"IconPixmap\" type=\"a(iiay)\" access=\"read\"/>") != null);
    try std.testing.expect(std.mem.indexOf(u8, xml, "<signal name=\"NewIcon\"></signal>") != null);
    try std.testing.expect(std.mem.endsWith(u8, xml, "</node>\n"));
}
