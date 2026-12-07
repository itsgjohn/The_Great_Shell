// SPDX-License-Identifier: GPL-3.0-or-later
//! The wifi half of `fake-network-manager`: a wifi device with three access
//! points (the third appears on `ap_add`), two saved connections, a settable
//! `WirelessEnabled` and an `ActivateConnection` that only logs. The manager
//! file serves the interfaces defined here.

const std = @import("std");
const dbus = @import("dbus");
const Bus = dbus.Bus;
const Message = dbus.Message;

pub const device_path = "/org/freedesktop/NetworkManager/Devices/1";
pub const home_access_point_path = "/org/freedesktop/NetworkManager/AccessPoint/1";
pub const open_access_point_path = "/org/freedesktop/NetworkManager/AccessPoint/2";
pub const neighbour_access_point_path = "/org/freedesktop/NetworkManager/AccessPoint/3";
pub const settings_path = "/org/freedesktop/NetworkManager/Settings";
pub const home_saved_path = "/org/freedesktop/NetworkManager/Settings/1";
pub const open_saved_path = "/org/freedesktop/NetworkManager/Settings/2";
const wireless_interface_name = "org.freedesktop.NetworkManager.Device.Wireless";
const manager_path = "/org/freedesktop/NetworkManager";
const manager_interface_name = "org.freedesktop.NetworkManager";
const properties_interface_name = "org.freedesktop.DBus.Properties";
const no_object = "/";
/// Flag bits as NetworkManager reports them: privacy, and a non-zero WPA mask.
const privacy_flag: u32 = 1;
const wpa_flags_secured: u32 = 0x100;

/// The radio, switched by `Properties.Set` on the manager.
var wireless_enabled = true;
/// False until `addNeighbour`.
var neighbour_visible = false;
/// The bus the handlers announce changes on.
pub var announce_bus: ?Bus = null;
/// Whether the home access point is the connected one, and how strong it is;
/// the manager file keeps these in step with its `wifi <strength>` lines.
pub var home_connected = false;
pub var home_strength: u8 = 0;

/// One access point the fake serves; the getters find it through the
/// object's context.
pub const FakeAccessPoint = struct {
    ssid: []const u8,
    /// Null for the home one, whose strength follows `home_strength`.
    fixed_strength: ?u8,
    secured: bool,
};

pub var home_access_point = FakeAccessPoint{ .ssid = "Home Wifi", .fixed_strength = null, .secured = true };
pub var open_access_point = FakeAccessPoint{ .ssid = "Cafe Open", .fixed_strength = 55, .secured = false };
pub var neighbour_access_point = FakeAccessPoint{ .ssid = "Neighbour", .fixed_strength = 35, .secured = true };

/// A saved connection: the SSID it joins.
pub const FakeSaved = struct { ssid: []const u8 };
pub var home_saved = FakeSaved{ .ssid = "Home Wifi" };
pub var open_saved = FakeSaved{ .ssid = "Cafe Open" };

/// Makes the third access point appear and announces it.
pub fn addNeighbour(bus: Bus) !void {
    neighbour_visible = true;
    const signal = try bus.newSignal(device_path, wireless_interface_name, "AccessPointAdded");
    defer signal.unref();
    try signal.appendObjectPath(neighbour_access_point_path);
    try bus.send(signal);
}

fn announceWirelessEnabled(bus: Bus) !void {
    const signal = try bus.newSignal(manager_path, properties_interface_name, "PropertiesChanged");
    defer signal.unref();
    try signal.appendString(manager_interface_name);
    try signal.openContainer(.array, "{sv}");
    try signal.openContainer(.dict_entry, "sv");
    try signal.appendString("WirelessEnabled");
    try signal.openContainer(.variant, "b");
    try signal.appendBool(wireless_enabled);
    try signal.closeContainer();
    try signal.closeContainer();
    try signal.closeContainer();
    try signal.appendStringArray(&.{});
    try bus.send(signal);
}

// ---- properties ----

fn accessPointOf(context: ?*anyopaque) *const FakeAccessPoint {
    return @ptrCast(@alignCast(context.?));
}

fn getStrength(context: ?*anyopaque, value: Message) anyerror!void {
    try value.appendByte(accessPointOf(context).fixed_strength orelse home_strength);
}

fn getSsid(context: ?*anyopaque, value: Message) anyerror!void {
    try value.appendBytes(accessPointOf(context).ssid);
}

fn getFlags(context: ?*anyopaque, value: Message) anyerror!void {
    try value.appendUint32(if (accessPointOf(context).secured) privacy_flag else 0);
}

fn getSecurityFlags(context: ?*anyopaque, value: Message) anyerror!void {
    try value.appendUint32(if (accessPointOf(context).secured) wpa_flags_secured else 0);
}

/// `WirelessEnabled` of the manager.
pub fn getWirelessEnabled(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendBool(wireless_enabled);
}

/// Setter of the manager's `WirelessEnabled`; announces the change.
pub fn setWirelessEnabled(_: ?*anyopaque, value: Message) anyerror!void {
    const on = try value.readBool();
    std.log.info("fake: wireless enabled {}", .{on});
    if (on == wireless_enabled) return;
    wireless_enabled = on;
    if (announce_bus) |bus| try announceWirelessEnabled(bus);
}

fn getActiveAccessPoint(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendObjectPath(if (home_connected) home_access_point_path else no_object);
}

// ---- methods ----

/// `GetDevices` of the manager.
pub fn getDevices(_: ?*anyopaque, _: Message, reply: Message) anyerror!void {
    try reply.openContainer(.array, "o");
    try reply.appendObjectPath(device_path);
    try reply.closeContainer();
}

/// `ActivateConnection` of the manager; only logs what it was asked.
pub fn activateConnection(_: ?*anyopaque, call: Message, reply: Message) anyerror!void {
    const connection = try call.readObjectPath();
    const device = try call.readObjectPath();
    const specific = try call.readObjectPath();
    std.log.info("fake: activate {s} on {s} with {s}", .{ connection, device, specific });
    try reply.appendObjectPath(no_object);
}

fn getAccessPoints(_: ?*anyopaque, _: Message, reply: Message) anyerror!void {
    try reply.openContainer(.array, "o");
    if (wireless_enabled) {
        try reply.appendObjectPath(home_access_point_path);
        try reply.appendObjectPath(open_access_point_path);
        if (neighbour_visible) try reply.appendObjectPath(neighbour_access_point_path);
    }
    try reply.closeContainer();
}

fn listConnections(_: ?*anyopaque, _: Message, reply: Message) anyerror!void {
    try reply.openContainer(.array, "o");
    try reply.appendObjectPath(home_saved_path);
    try reply.appendObjectPath(open_saved_path);
    try reply.closeContainer();
}

// A saved connection's settings: a non-wifi group first, which the shell skips.
fn getSettings(context: ?*anyopaque, _: Message, reply: Message) anyerror!void {
    const saved: *const FakeSaved = @ptrCast(@alignCast(context.?));
    try reply.openContainer(.array, "{sa{sv}}");
    try appendConnectionGroup(reply);
    try appendWirelessGroup(reply, saved.ssid);
    try reply.closeContainer();
}

// The `connection` group, which every saved connection has.
fn appendConnectionGroup(reply: Message) !void {
    try reply.openContainer(.dict_entry, "sa{sv}");
    try reply.appendString("connection");
    try reply.openContainer(.array, "{sv}");
    try reply.openContainer(.dict_entry, "sv");
    try reply.appendString("id");
    try reply.openContainer(.variant, "s");
    try reply.appendString("saved");
    try reply.closeContainer();
    try reply.closeContainer();
    try reply.closeContainer();
    try reply.closeContainer();
}

// The wifi group, whose `ssid` says which network the connection joins.
fn appendWirelessGroup(reply: Message, ssid: []const u8) !void {
    try reply.openContainer(.dict_entry, "sa{sv}");
    try reply.appendString("802-11-wireless");
    try reply.openContainer(.array, "{sv}");
    try reply.openContainer(.dict_entry, "sv");
    try reply.appendString("ssid");
    try reply.openContainer(.variant, "ay");
    try reply.appendBytes(ssid);
    try reply.closeContainer();
    try reply.closeContainer();
    try reply.closeContainer();
    try reply.closeContainer();
}

// ---- interfaces ----

pub const wireless_interface: dbus.Interface = .{
    .name = wireless_interface_name,
    .properties = &.{.{ .name = "ActiveAccessPoint", .signature = "o", .get = getActiveAccessPoint }},
    .methods = &.{.{ .name = "GetAccessPoints", .out_signature = "ao", .handler = getAccessPoints }},
    .signals = &.{
        .{ .name = "AccessPointAdded", .signature = "o" },
        .{ .name = "AccessPointRemoved", .signature = "o" },
    },
};

pub const settings_interface: dbus.Interface = .{
    .name = "org.freedesktop.NetworkManager.Settings",
    .methods = &.{.{ .name = "ListConnections", .out_signature = "ao", .handler = listConnections }},
};

pub const saved_interface: dbus.Interface = .{
    .name = "org.freedesktop.NetworkManager.Settings.Connection",
    .methods = &.{.{ .name = "GetSettings", .out_signature = "a{sa{sv}}", .handler = getSettings }},
};

pub const access_point_interface: dbus.Interface = .{
    .name = "org.freedesktop.NetworkManager.AccessPoint",
    .properties = &.{
        .{ .name = "Strength", .signature = "y", .get = getStrength },
        .{ .name = "Ssid", .signature = "ay", .get = getSsid },
        .{ .name = "Flags", .signature = "u", .get = getFlags },
        .{ .name = "WpaFlags", .signature = "u", .get = getSecurityFlags },
        .{ .name = "RsnFlags", .signature = "u", .get = getSecurityFlags },
    },
};
