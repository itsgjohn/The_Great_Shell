// SPDX-License-Identifier: GPL-3.0-or-later
//! `fake-network-manager`: a stand-in for NetworkManager for the indicator
//! checks. It claims `org.freedesktop.NetworkManager` on the system bus (the
//! one `DBUS_SYSTEM_BUS_ADDRESS` names) and exports the manager, an active
//! wifi connection with its access point, and an active wired connection.
//! A line on stdin changes what is primary and announces it with
//! `PropertiesChanged`: `wifi <strength>`, `ethernet` or `offline`.
//! For the network popout it also serves a wifi device with three access
//! points (the third appears on the stdin line `ap_add`), two saved
//! connections, `WirelessEnabled` (settable) and `ActivateConnection`, which
//! it only logs.
//! Usage: fake-network-manager <wifi <strength>|ethernet|offline>

const std = @import("std");
const dbus = @import("dbus");
const Bus = dbus.Bus;
const Message = dbus.Message;
const fake_wifi = @import("fake_wifi.zig");

const service_name = "org.freedesktop.NetworkManager";
const manager_path = "/org/freedesktop/NetworkManager";
const wifi_active_path = "/org/freedesktop/NetworkManager/ActiveConnection/1";
const wired_active_path = "/org/freedesktop/NetworkManager/ActiveConnection/2";
const no_object = "/";
const properties_interface_name = "org.freedesktop.DBus.Properties";
const manager_interface_name = "org.freedesktop.NetworkManager";
const access_point_interface_name = "org.freedesktop.NetworkManager.AccessPoint";
const usage_text = "Usage: fake-network-manager <wifi <strength>|ethernet|offline>\n";
const usage_status = 2;
const failure_status = 1;
const line_capacity = 64;
const stdin_fd = 0;

/// NetworkManager's `State` numbers the fake reports.
const state_disconnected: u32 = 20;
const state_connected_global: u32 = 70;

const Connection = enum { offline, wifi, ethernet };

/// What the fake says is going on.
const Network = struct {
    connection: Connection = .offline,
    strength: u8 = 0,

    fn state(self: Network) u32 {
        return if (self.connection == .offline) state_disconnected else state_connected_global;
    }

    fn primaryPath(self: Network) [:0]const u8 {
        return switch (self.connection) {
            .offline => no_object,
            .wifi => wifi_active_path,
            .ethernet => wired_active_path,
        };
    }

    fn typeName(self: Network) [:0]const u8 {
        return switch (self.connection) {
            .offline => "",
            .wifi => "802-11-wireless",
            .ethernet => "802-3-ethernet",
        };
    }
};

var network: Network = .{};
/// Claims the name, exports the objects and serves until killed.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    network = parseNetwork(args[1..]) orelse return usage(init.io);

    const bus = Bus.openSystem() catch |err| {
        std.log.err("cannot open the system bus: {s}", .{@errorName(err)});
        return failure_status;
    };
    defer bus.close();
    if (try bus.requestName(service_name) != .owned) {
        std.log.err("{s} is already taken", .{service_name});
        return failure_status;
    }
    const manager = try dbus.ExportedObject.create(init.gpa, bus, manager_path, &manager_interface, null);
    defer manager.destroy();
    const wifi_active = try dbus.ExportedObject.create(init.gpa, bus, wifi_active_path, &wifi_active_interface, null);
    defer wifi_active.destroy();
    const wired_active = try dbus.ExportedObject.create(init.gpa, bus, wired_active_path, &wired_active_interface, null);
    defer wired_active.destroy();
    const home_point = try dbus.ExportedObject.create(init.gpa, bus, fake_wifi.home_access_point_path, &fake_wifi.access_point_interface, &fake_wifi.home_access_point);
    defer home_point.destroy();
    const open_point = try dbus.ExportedObject.create(init.gpa, bus, fake_wifi.open_access_point_path, &fake_wifi.access_point_interface, &fake_wifi.open_access_point);
    defer open_point.destroy();
    const neighbour_point = try dbus.ExportedObject.create(init.gpa, bus, fake_wifi.neighbour_access_point_path, &fake_wifi.access_point_interface, &fake_wifi.neighbour_access_point);
    defer neighbour_point.destroy();
    const device = try dbus.ExportedObject.create(init.gpa, bus, fake_wifi.device_path, &fake_wifi.wireless_interface, null);
    defer device.destroy();
    const settings = try dbus.ExportedObject.create(init.gpa, bus, fake_wifi.settings_path, &fake_wifi.settings_interface, null);
    defer settings.destroy();
    const home_connection = try dbus.ExportedObject.create(init.gpa, bus, fake_wifi.home_saved_path, &fake_wifi.saved_interface, &fake_wifi.home_saved);
    defer home_connection.destroy();
    const open_connection = try dbus.ExportedObject.create(init.gpa, bus, fake_wifi.open_saved_path, &fake_wifi.saved_interface, &fake_wifi.open_saved);
    defer open_connection.destroy();
    fake_wifi.announce_bus = bus;
    shareWithWifi();
    try serve(bus);
    return 0;
}

fn usage(io: std.Io) !u8 {
    try std.Io.File.stderr().writeStreamingAll(io, usage_text);
    return usage_status;
}

/// Reads `wifi <strength>`, `ethernet` or `offline` from words.
fn parseNetwork(words: []const [:0]const u8) ?Network {
    if (words.len == 0) return null;
    if (std.mem.eql(u8, words[0], "offline")) return .{};
    if (std.mem.eql(u8, words[0], "ethernet")) return .{ .connection = .ethernet };
    if (!std.mem.eql(u8, words[0], "wifi") or words.len != 2) return null;
    const strength = std.fmt.parseInt(u8, words[1], 10) catch return null;
    return .{ .connection = .wifi, .strength = strength };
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

fn applyLine(bus: Bus, line: []const u8) !void {
    if (std.mem.eql(u8, std.mem.trim(u8, line, " "), "ap_add")) return fake_wifi.addNeighbour(bus);
    var storage: [2][:0]const u8 = undefined;
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    var count: usize = 0;
    var terminated: [2][line_capacity:0]u8 = undefined;
    while (words.next()) |word| : (count += 1) {
        if (count == storage.len) return;
        @memcpy(terminated[count][0..word.len], word);
        terminated[count][word.len] = 0;
        storage[count] = terminated[count][0..word.len :0];
    }
    const next = parseNetwork(storage[0..count]) orelse return;
    const manager_changed = next.connection != network.connection;
    network = next;
    shareWithWifi();
    // The access point is only announced while it is the primary connection;
    // a manager change makes the shell read it afresh anyway.
    if (manager_changed) try announceManager(bus);
    if (next.connection == .wifi) try announceStrength(bus);
}

// Sends PropertiesChanged for the manager with everything that follows from
// the primary connection, which is what NetworkManager does.
fn announceManager(bus: Bus) !void {
    const signal = try bus.newSignal(manager_path, properties_interface_name, "PropertiesChanged");
    defer signal.unref();
    try signal.appendString(manager_interface_name);
    try signal.openContainer(.array, "{sv}");
    try appendEntry(signal, "State", "u", network.state());
    try appendEntry(signal, "PrimaryConnection", "o", network.primaryPath());
    try appendEntry(signal, "PrimaryConnectionType", "s", network.typeName());
    try signal.closeContainer();
    try signal.appendStringArray(&.{});
    try bus.send(signal);
}

fn announceStrength(bus: Bus) !void {
    const signal = try bus.newSignal(fake_wifi.home_access_point_path, properties_interface_name, "PropertiesChanged");
    defer signal.unref();
    try signal.appendString(access_point_interface_name);
    try signal.openContainer(.array, "{sv}");
    try appendEntry(signal, "Strength", "y", network.strength);
    try signal.closeContainer();
    try signal.appendStringArray(&.{});
    try bus.send(signal);
}

fn appendEntry(message: Message, name: [:0]const u8, comptime signature: [:0]const u8, value: anytype) !void {
    try message.openContainer(.dict_entry, "sv");
    try message.appendString(name);
    try message.openContainer(.variant, signature);
    try appendValue(message, signature, value);
    try message.closeContainer();
    try message.closeContainer();
}

fn appendValue(message: Message, comptime signature: [:0]const u8, value: anytype) !void {
    // Object paths and strings share a Zig type but not a D-Bus type.
    if (comptime std.mem.eql(u8, signature, "o")) return message.appendObjectPath(value);
    switch (@TypeOf(value)) {
        u32 => try message.appendUint32(value),
        u8 => try message.appendByte(value),
        [:0]const u8 => try message.appendString(value),
        else => @compileError("unsupported property type"),
    }
}

// ---- property getters ----

fn getState(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendUint32(network.state());
}

fn getPrimaryConnection(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendObjectPath(network.primaryPath());
}

fn getPrimaryConnectionType(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendString(network.typeName());
}

fn getWifiSpecificObject(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendObjectPath(fake_wifi.home_access_point_path);
}

fn getWiredSpecificObject(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendObjectPath(no_object);
}

// Tells the wifi half what it needs to know of the network.
fn shareWithWifi() void {
    fake_wifi.home_connected = network.connection == .wifi;
    fake_wifi.home_strength = network.strength;
}

const manager_interface: dbus.Interface = .{
    .name = manager_interface_name,
    .properties = &.{
        .{ .name = "State", .signature = "u", .get = getState },
        .{ .name = "PrimaryConnection", .signature = "o", .get = getPrimaryConnection },
        .{ .name = "PrimaryConnectionType", .signature = "s", .get = getPrimaryConnectionType },
        .{ .name = "WirelessEnabled", .signature = "b", .get = fake_wifi.getWirelessEnabled, .set = fake_wifi.setWirelessEnabled },
    },
    .methods = &.{
        .{ .name = "GetDevices", .out_signature = "ao", .handler = fake_wifi.getDevices },
        .{ .name = "ActivateConnection", .in_signature = "ooo", .out_signature = "o", .handler = fake_wifi.activateConnection },
    },
};

const wifi_active_interface: dbus.Interface = .{
    .name = "org.freedesktop.NetworkManager.Connection.Active",
    .properties = &.{.{ .name = "SpecificObject", .signature = "o", .get = getWifiSpecificObject }},
};

const wired_active_interface: dbus.Interface = .{
    .name = "org.freedesktop.NetworkManager.Connection.Active",
    .properties = &.{.{ .name = "SpecificObject", .signature = "o", .get = getWiredSpecificObject }},
};

test "the starting network is read from words" {
    const wifi = parseNetwork(&.{ "wifi", "70" }).?;
    try std.testing.expectEqual(Connection.wifi, wifi.connection);
    try std.testing.expectEqual(@as(u8, 70), wifi.strength);
    try std.testing.expectEqual(Connection.ethernet, parseNetwork(&.{"ethernet"}).?.connection);
    try std.testing.expectEqual(Connection.offline, parseNetwork(&.{"offline"}).?.connection);
    try std.testing.expect(parseNetwork(&.{"wifi"}) == null);
    try std.testing.expect(parseNetwork(&.{ "wifi", "loud" }) == null);
}
