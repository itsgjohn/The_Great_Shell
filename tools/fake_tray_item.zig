// SPDX-License-Identifier: GPL-3.0-or-later
//! `fake-tray-item`: a StatusNotifierItem for the headless tray checks. It
//! shows a solid square of the colour given on the command line, registers
//! with the session bus's watcher (again whenever a new watcher appears) and
//! prints each call it gets, such as `Activate 0 0`, to stdout. It runs until
//! killed. Usage: fake-tray-item <#rrggbb> [id]

const std = @import("std");
const dbus = @import("dbus");
const Bus = dbus.Bus;
const Message = dbus.Message;

const item_path = "/StatusNotifierItem";
const item_interface_name = "org.kde.StatusNotifierItem";
const watcher_name = "org.kde.StatusNotifierWatcher";
const watcher_path = "/StatusNotifierWatcher";
const watcher_owner_rule = "type='signal',sender='org.freedesktop.DBus',member='NameOwnerChanged',arg0='" ++ watcher_name ++ "'";
/// Side of the square icon, a common tray pixmap size.
const icon_side = 22;
const argb_bytes_per_pixel = 4;
const opaque_alpha = 0xff;
const default_id = "fake-tray-item";
const usage_status = 2;
const failure_status = 1;
const usage_text = "Usage: fake-tray-item <#rrggbb> [id]\n";
/// Longest line printed for one call.
const line_capacity = 128;

/// What the item shows and where it prints.
const FakeItem = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    bus: Bus,
    id: [:0]const u8,
    argb_pixels: [icon_side * icon_side * argb_bytes_per_pixel]u8,

    fn fromContext(context: ?*anyopaque) *FakeItem {
        return @ptrCast(@alignCast(context.?));
    }

    fn print(self: *FakeItem, comptime format: []const u8, arguments: anytype) !void {
        var buffer: [line_capacity]u8 = undefined;
        const line = try std.fmt.bufPrint(&buffer, format ++ "\n", arguments);
        try std.Io.File.stdout().writeStreamingAll(self.io, line);
    }
};

/// Exports the item, registers it and serves calls until killed.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2 or args.len > 3) return usage(init.io);
    const rgb = parseColour(args[1]) orelse return usage(init.io);
    const allocator = init.gpa;

    const bus = Bus.openSession() catch |err| {
        std.log.err("cannot open the session bus: {s}", .{@errorName(err)});
        return failure_status;
    };
    defer bus.close();
    var item: FakeItem = .{
        .allocator = allocator,
        .io = init.io,
        .bus = bus,
        .id = if (args.len == 3) args[2] else default_id,
        .argb_pixels = solidSquare(rgb),
    };
    const object = try dbus.ExportedObject.create(allocator, bus, item_path, &item_interface, &item);
    defer object.destroy();
    const match = try dbus.callbacks.addMatch(allocator, bus, watcher_owner_rule, onWatcherOwnerChanged, &item);
    defer match.remove();
    try register(&item);
    try serve(bus);
    return 0;
}

fn usage(io: std.Io) !u8 {
    try std.Io.File.stderr().writeStreamingAll(io, usage_text);
    return usage_status;
}

/// Reads `#rrggbb` (the `#` is optional) into red, green and blue.
fn parseColour(text: []const u8) ?[3]u8 {
    const digits = if (std.mem.startsWith(u8, text, "#")) text[1..] else text;
    if (digits.len != 6) return null;
    var rgb: [3]u8 = undefined;
    for (&rgb, 0..) |*channel, index| {
        channel.* = std.fmt.parseInt(u8, digits[index * 2 ..][0..2], 16) catch return null;
    }
    return rgb;
}

// Every pixel opaque `rgb`, alpha byte first as the spec wants.
fn solidSquare(rgb: [3]u8) [icon_side * icon_side * argb_bytes_per_pixel]u8 {
    var pixels: [icon_side * icon_side * argb_bytes_per_pixel]u8 = undefined;
    var offset: usize = 0;
    while (offset < pixels.len) : (offset += argb_bytes_per_pixel) {
        pixels[offset..][0..argb_bytes_per_pixel].* = .{ opaque_alpha, rgb[0], rgb[1], rgb[2] };
    }
    return pixels;
}

// Waits on the bus forever; the process ends when it is killed.
fn serve(bus: Bus) !void {
    while (true) {
        var poll_fds = [_]std.posix.pollfd{.{ .fd = try bus.fd(), .events = try bus.events(), .revents = 0 }};
        const timeout_ms = try bus.timeoutMs() orelse -1;
        _ = try std.posix.poll(&poll_fds, timeout_ms);
        try bus.process();
    }
}

// Asks the watcher to list us under our unique name. A missing watcher is
// fine: we register when it appears.
fn register(item: *FakeItem) !void {
    const call = try item.bus.newMethodCall(watcher_name, watcher_path, watcher_name, "RegisterStatusNotifierItem");
    defer call.unref();
    try call.appendString(try item.bus.uniqueName());
    try dbus.callbacks.callAsync(item.allocator, item.bus, call, onRegistered, item);
}

fn onRegistered(context: ?*anyopaque, reply: Message) void {
    const item = FakeItem.fromContext(context);
    if (reply.errorName()) |name| {
        std.log.info("no watcher yet ({s}), waiting for one", .{name});
        return;
    }
    const unique_name = item.bus.uniqueName() catch return;
    std.log.info("registered as {s}", .{unique_name});
}

fn onWatcherOwnerChanged(context: ?*anyopaque, message: Message) void {
    _ = message.readString() catch return; // The name, fixed by the rule.
    _ = message.readString() catch return; // The old owner.
    const new_owner = message.readString() catch return;
    if (new_owner.len == 0) return;
    register(FakeItem.fromContext(context)) catch |err| {
        std.log.err("cannot register: {s}", .{@errorName(err)});
    };
}

fn getId(context: ?*anyopaque, value: Message) anyerror!void {
    try value.appendString(FakeItem.fromContext(context).id);
}

fn getStatus(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendString("Active");
}

fn getEmptyString(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendString("");
}

fn getPixmaps(context: ?*anyopaque, value: Message) anyerror!void {
    try value.openContainer(.array, "(iiay)");
    try value.openContainer(.structure, "iiay");
    try value.appendInt32(icon_side);
    try value.appendInt32(icon_side);
    try value.appendBytes(&FakeItem.fromContext(context).argb_pixels);
    try value.closeContainer();
    try value.closeContainer();
}

fn handleActivate(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    try printPosition(context, call, "Activate");
}

fn handleSecondaryActivate(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    try printPosition(context, call, "SecondaryActivate");
}

fn handleContextMenu(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    try printPosition(context, call, "ContextMenu");
}

fn printPosition(context: ?*anyopaque, call: Message, comptime name: []const u8) !void {
    const x = try call.readInt32();
    const y = try call.readInt32();
    try FakeItem.fromContext(context).print(name ++ " {d} {d}", .{ x, y });
}

fn handleScroll(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    const delta = try call.readInt32();
    const orientation = try call.readString();
    try FakeItem.fromContext(context).print("Scroll {d} {s}", .{ delta, orientation });
}

const item_interface: dbus.Interface = .{
    .name = item_interface_name,
    .methods = &.{
        .{ .name = "Activate", .in_signature = "ii", .handler = handleActivate },
        .{ .name = "SecondaryActivate", .in_signature = "ii", .handler = handleSecondaryActivate },
        .{ .name = "ContextMenu", .in_signature = "ii", .handler = handleContextMenu },
        .{ .name = "Scroll", .in_signature = "is", .handler = handleScroll },
    },
    .properties = &.{
        .{ .name = "Id", .signature = "s", .get = getId },
        .{ .name = "Title", .signature = "s", .get = getId },
        .{ .name = "Status", .signature = "s", .get = getStatus },
        .{ .name = "IconName", .signature = "s", .get = getEmptyString },
        .{ .name = "IconThemePath", .signature = "s", .get = getEmptyString },
        .{ .name = "IconPixmap", .signature = "a(iiay)", .get = getPixmaps },
    },
    .signals = &.{
        .{ .name = "NewIcon" },
        .{ .name = "NewStatus", .signature = "s" },
    },
};

test "colours are read with or without the hash" {
    try std.testing.expectEqual([3]u8{ 0x12, 0xab, 0xff }, parseColour("#12abff").?);
    try std.testing.expectEqual([3]u8{ 0, 0, 0 }, parseColour("000000").?);
    try std.testing.expect(parseColour("#12ab") == null);
    try std.testing.expect(parseColour("#zzzzzz") == null);
}

test "the square is opaque and alpha first" {
    const pixels = solidSquare(.{ 1, 2, 3 });
    try std.testing.expectEqualSlices(u8, &.{ opaque_alpha, 1, 2, 3 }, pixels[0..4]);
    try std.testing.expectEqualSlices(u8, &.{ opaque_alpha, 1, 2, 3 }, pixels[pixels.len - 4 ..]);
}
