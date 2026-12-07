// SPDX-License-Identifier: GPL-3.0-or-later
//! `fake-bluez`: a stand-in for BlueZ for the indicator checks. It claims
//! `org.bluez` on the system bus (the one `DBUS_SYSTEM_BUS_ADDRESS` names),
//! exports one adapter and an object manager at `/` with up to three devices,
//! and changes them on stdin lines, announcing each change like BlueZ:
//!   `power on|off`, `connect <n>`, `disconnect <n>`, `add <n>`, `remove <n>`
//! where n is a device number 1..3. Devices are paired, named "Device <n>"
//! and device 1 is a headset. `Powered` can be set, and `Connect` and
//! `Disconnect` on a device log a line and change `Connected`.
//! Usage: fake-bluez <on|off>   (the adapter's starting power)

const std = @import("std");
const dbus = @import("dbus");
const Bus = dbus.Bus;
const Message = dbus.Message;

const service_name = "org.bluez";
const root_path = "/";
const adapter_path = "/org/bluez/hci0";
const adapter_interface_name = "org.bluez.Adapter1";
const device_interface_name = "org.bluez.Device1";
const properties_interface_name = "org.freedesktop.DBus.Properties";
const object_manager_interface_name = "org.freedesktop.DBus.ObjectManager";
const usage_text = "Usage: fake-bluez <on|off>\n";
const usage_status = 2;
const failure_status = 1;
const line_capacity = 64;
const stdin_fd = 0;
const device_count = 3;

/// One device the fake can show; exists only between `add` and `remove`.
const Device = struct {
    number: usize,
    path: [:0]const u8,
    exists: bool = false,
    connected: bool = false,
    object: ?*dbus.ExportedObject = null,
};

var adapter_powered = false;
var devices = [device_count]Device{
    .{ .number = 1, .path = "/org/bluez/hci0/dev_1" },
    .{ .number = 2, .path = "/org/bluez/hci0/dev_2" },
    .{ .number = 3, .path = "/org/bluez/hci0/dev_3" },
};
var allocator: std.mem.Allocator = undefined;
/// The bus, for changes made by a method call; set once it is open.
var announce_bus: ?Bus = null;

/// Claims the name, exports the objects and serves until killed.
pub fn main(init: std.process.Init) !u8 {
    allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return usage(init.io);
    if (std.mem.eql(u8, args[1], "on")) {
        adapter_powered = true;
    } else if (!std.mem.eql(u8, args[1], "off")) {
        return usage(init.io);
    }

    const bus = Bus.openSystem() catch |err| {
        std.log.err("cannot open the system bus: {s}", .{@errorName(err)});
        return failure_status;
    };
    defer bus.close();
    announce_bus = bus;
    if (try bus.requestName(service_name) != .owned) {
        std.log.err("{s} is already taken", .{service_name});
        return failure_status;
    }
    const manager = try dbus.ExportedObject.create(allocator, bus, root_path, &object_manager_interface, null);
    defer manager.destroy();
    const adapter = try dbus.ExportedObject.create(allocator, bus, adapter_path, &adapter_interface, null);
    defer adapter.destroy();
    defer for (&devices) |*device| removeObject(device);
    try serve(bus);
    return 0;
}

fn usage(io: std.Io) !u8 {
    try std.Io.File.stderr().writeStreamingAll(io, usage_text);
    return usage_status;
}

// Waits for bus traffic and stdin lines until killed. Once stdin closes it
// only serves the bus.
fn serve(bus: Bus) !void {
    var stdin_open = true;
    var line_buffer: [line_capacity]u8 = undefined;
    var line_len: usize = 0;
    while (true) {
        var poll_fds = [_]std.posix.pollfd{
            .{ .fd = try bus.fd(), .events = try bus.events(), .revents = 0 },
            .{ .fd = if (stdin_open) stdin_fd else -1, .events = std.posix.POLL.IN, .revents = 0 },
        };
        const timeout_ms = try bus.timeoutMs() orelse -1;
        _ = try std.posix.poll(&poll_fds, timeout_ms);
        try bus.process();
        if (poll_fds[1].revents == 0) continue;
        const count = try std.posix.read(stdin_fd, line_buffer[line_len..]);
        if (count == 0) {
            stdin_open = false;
            continue;
        }
        line_len = try handleLines(bus, &line_buffer, line_len + count);
    }
}

// Applies every complete line in the buffer and returns how many bytes of an
// unfinished line remain at its start.
fn handleLines(bus: Bus, buffer: *[line_capacity]u8, len: usize) !usize {
    var start: usize = 0;
    while (std.mem.indexOfScalarPos(u8, buffer[0..len], start, '\n')) |end| {
        try applyLine(bus, buffer[start..end]);
        start = end + 1;
    }
    const rest = len - start;
    std.mem.copyForwards(u8, buffer[0..rest], buffer[start..len]);
    // A line that fills the buffer without ending is garbage; drop it.
    return if (rest == line_capacity) 0 else rest;
}

/// The change one line asks for.
const Command = union(enum) {
    power: bool,
    connect: usize,
    disconnect: usize,
    add: usize,
    remove: usize,
};

/// Reads `power on|off` or `<verb> <device number>`; null for anything else.
fn parseCommand(line: []const u8) ?Command {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    const verb = words.next() orelse return null;
    const argument = words.next() orelse return null;
    if (words.next() != null) return null;
    if (std.mem.eql(u8, verb, "power")) {
        if (std.mem.eql(u8, argument, "on")) return .{ .power = true };
        if (std.mem.eql(u8, argument, "off")) return .{ .power = false };
        return null;
    }
    const number = std.fmt.parseInt(usize, argument, 10) catch return null;
    if (number < 1 or number > device_count) return null;
    if (std.mem.eql(u8, verb, "connect")) return .{ .connect = number };
    if (std.mem.eql(u8, verb, "disconnect")) return .{ .disconnect = number };
    if (std.mem.eql(u8, verb, "add")) return .{ .add = number };
    if (std.mem.eql(u8, verb, "remove")) return .{ .remove = number };
    return null;
}

fn applyLine(bus: Bus, line: []const u8) !void {
    const command = parseCommand(line) orelse return;
    switch (command) {
        .power => |on| {
            adapter_powered = on;
            try announceProperty(bus, adapter_path, adapter_interface_name, "Powered", on);
        },
        .connect => |number| try setConnected(bus, &devices[number - 1], true),
        .disconnect => |number| try setConnected(bus, &devices[number - 1], false),
        .add => |number| try addDevice(bus, &devices[number - 1]),
        .remove => |number| try removeDevice(bus, &devices[number - 1]),
    }
}

fn setConnected(bus: Bus, device: *Device, connected: bool) !void {
    std.log.info("fake: device {d} connected {}", .{ device.number, connected });
    if (!device.exists) return;
    device.connected = connected;
    try announceProperty(bus, device.path, device_interface_name, "Connected", connected);
}

fn addDevice(bus: Bus, device: *Device) !void {
    if (device.exists) return;
    device.object = try dbus.ExportedObject.create(allocator, bus, device.path, &device_interface, device);
    device.exists = true;
    const signal = try bus.newSignal(root_path, object_manager_interface_name, "InterfacesAdded");
    defer signal.unref();
    try signal.appendObjectPath(device.path);
    try signal.openContainer(.array, "{sa{sv}}");
    try appendDeviceInterface(signal, device);
    try signal.closeContainer();
    try bus.send(signal);
}

fn removeDevice(bus: Bus, device: *Device) !void {
    if (!device.exists) return;
    removeObject(device);
    const signal = try bus.newSignal(root_path, object_manager_interface_name, "InterfacesRemoved");
    defer signal.unref();
    try signal.appendObjectPath(device.path);
    try signal.appendStringArray(&.{device_interface_name});
    try bus.send(signal);
}

// Takes the device off the bus and forgets its state.
fn removeObject(device: *Device) void {
    if (device.object) |object| object.destroy();
    device.object = null;
    device.exists = false;
    device.connected = false;
}

fn announceProperty(bus: Bus, path: [:0]const u8, interface: [:0]const u8, name: [:0]const u8, value: bool) !void {
    const signal = try bus.newSignal(path, properties_interface_name, "PropertiesChanged");
    defer signal.unref();
    try signal.appendString(interface);
    try signal.openContainer(.array, "{sv}");
    try appendBoolEntry(signal, name, value);
    try signal.closeContainer();
    try signal.appendStringArray(&.{});
    try bus.send(signal);
}

fn appendBoolEntry(message: Message, name: [:0]const u8, value: bool) !void {
    try message.openContainer(.dict_entry, "sv");
    try message.appendString(name);
    try message.openContainer(.variant, "b");
    try message.appendBool(value);
    try message.closeContainer();
    try message.closeContainer();
}

fn appendStringEntry(message: Message, name: [:0]const u8, value: [:0]const u8) !void {
    try message.openContainer(.dict_entry, "sv");
    try message.appendString(name);
    try message.openContainer(.variant, "s");
    try message.appendString(value);
    try message.closeContainer();
    try message.closeContainer();
}

const name_capacity = 16;
var name_buffers: [device_count][name_capacity]u8 = undefined;

// "Device <n>"; the bytes live in a global so the slice stays valid.
fn deviceName(device: *const Device) [:0]const u8 {
    return std.fmt.bufPrintSentinel(&name_buffers[device.number - 1], "Device {d}", .{device.number}, 0) catch unreachable;
}

fn deviceIcon(device: *const Device) [:0]const u8 {
    return if (device.number == 1) "audio-headset" else "computer";
}

// One `{sa{sv}}` entry: the Device1 interface with its properties.
fn appendDeviceInterface(message: Message, device: *const Device) !void {
    try message.openContainer(.dict_entry, "sa{sv}");
    try message.appendString(device_interface_name);
    try message.openContainer(.array, "{sv}");
    try appendBoolEntry(message, "Connected", device.connected);
    try appendBoolEntry(message, "Paired", true);
    try appendStringEntry(message, "Alias", deviceName(device));
    try appendStringEntry(message, "Icon", deviceIcon(device));
    try message.closeContainer();
    try message.closeContainer();
}

fn appendAdapterInterface(message: Message) !void {
    try message.openContainer(.dict_entry, "sa{sv}");
    try message.appendString(adapter_interface_name);
    try message.openContainer(.array, "{sv}");
    try appendBoolEntry(message, "Powered", adapter_powered);
    try message.closeContainer();
    try message.closeContainer();
}

// ---- methods and property getters ----

fn getManagedObjects(_: ?*anyopaque, _: Message, reply: Message) anyerror!void {
    try reply.openContainer(.array, "{oa{sa{sv}}}");
    try appendManagedObject(reply, adapter_path, null);
    for (&devices) |*device| {
        if (device.exists) try appendManagedObject(reply, device.path, device);
    }
    try reply.closeContainer();
}

// One `{oa{sa{sv}}}` entry: the adapter when `device` is null, else the device.
fn appendManagedObject(reply: Message, path: [:0]const u8, device: ?*const Device) !void {
    try reply.openContainer(.dict_entry, "oa{sa{sv}}");
    try reply.appendObjectPath(path);
    try reply.openContainer(.array, "{sa{sv}}");
    if (device) |entry| {
        try appendDeviceInterface(reply, entry);
    } else {
        try appendAdapterInterface(reply);
    }
    try reply.closeContainer();
    try reply.closeContainer();
}

fn getPowered(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendBool(adapter_powered);
}

fn getConnected(context: ?*anyopaque, value: Message) anyerror!void {
    const device: *const Device = @ptrCast(@alignCast(context.?));
    try value.appendBool(device.connected);
}

fn getPaired(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendBool(true);
}

fn getAlias(context: ?*anyopaque, value: Message) anyerror!void {
    const device: *const Device = @ptrCast(@alignCast(context.?));
    try value.appendString(deviceName(device));
}

fn getIcon(context: ?*anyopaque, value: Message) anyerror!void {
    const device: *const Device = @ptrCast(@alignCast(context.?));
    try value.appendString(deviceIcon(device));
}

// `Properties.Set` of `Powered`: announces the change like BlueZ.
fn setPowered(_: ?*anyopaque, value: Message) anyerror!void {
    const on = try value.readBool();
    std.log.info("fake: powered {}", .{on});
    if (on == adapter_powered) return;
    adapter_powered = on;
    if (announce_bus) |bus| try announceProperty(bus, adapter_path, adapter_interface_name, "Powered", on);
}

fn connectDevice(context: ?*anyopaque, _: Message, _: Message) anyerror!void {
    const device: *Device = @ptrCast(@alignCast(context.?));
    if (announce_bus) |bus| try setConnected(bus, device, true);
}

fn disconnectDevice(context: ?*anyopaque, _: Message, _: Message) anyerror!void {
    const device: *Device = @ptrCast(@alignCast(context.?));
    if (announce_bus) |bus| try setConnected(bus, device, false);
}

const object_manager_interface: dbus.Interface = .{
    .name = object_manager_interface_name,
    .methods = &.{.{ .name = "GetManagedObjects", .out_signature = "a{oa{sa{sv}}}", .handler = getManagedObjects }},
    .signals = &.{
        .{ .name = "InterfacesAdded", .signature = "oa{sa{sv}}" },
        .{ .name = "InterfacesRemoved", .signature = "oas" },
    },
};

const adapter_interface: dbus.Interface = .{
    .name = adapter_interface_name,
    .properties = &.{.{ .name = "Powered", .signature = "b", .get = getPowered, .set = setPowered }},
};

const device_interface: dbus.Interface = .{
    .name = device_interface_name,
    .methods = &.{
        .{ .name = "Connect", .handler = connectDevice },
        .{ .name = "Disconnect", .handler = disconnectDevice },
    },
    .properties = &.{
        .{ .name = "Connected", .signature = "b", .get = getConnected },
        .{ .name = "Paired", .signature = "b", .get = getPaired },
        .{ .name = "Alias", .signature = "s", .get = getAlias },
        .{ .name = "Icon", .signature = "s", .get = getIcon },
    },
};

test "lines are read as commands" {
    try std.testing.expectEqual(Command{ .power = false }, parseCommand("power off").?);
    try std.testing.expectEqual(Command{ .connect = 2 }, parseCommand("connect 2").?);
    try std.testing.expectEqual(Command{ .remove = 3 }, parseCommand("remove 3").?);
    try std.testing.expect(parseCommand("connect 4") == null);
    try std.testing.expect(parseCommand("power") == null);
    try std.testing.expect(parseCommand("add 1 2") == null);
}
