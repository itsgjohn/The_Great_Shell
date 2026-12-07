// SPDX-License-Identifier: GPL-3.0-or-later
//! What the bar knows about the network: how the machine is connected, the
//! wifi signal strength, and which icon and log line show that. No D-Bus
//! here, so it can be tested alone.

const std = @import("std");

/// NetworkManager's `State` from which the machine counts as connected
/// (`NM_STATE_CONNECTED_LOCAL`); below it the machine is offline.
pub const connected_state: u32 = 50;
/// From this strength (percent) up, the wifi icon shows full bars.
pub const strong_percent: u8 = 75;
/// From this strength up, three bars; below `weak_percent` one bar.
pub const good_percent: u8 = 50;
/// Below this strength the icon shows a single bar.
pub const weak_percent: u8 = 25;
/// The most a strength can be.
pub const full_percent: u8 = 100;
/// Room for the longest log text, "wifi 100%".
pub const text_capacity = 12;

/// The kind of the primary connection, from NetworkManager's
/// `PrimaryConnectionType` (a NetworkManager setting type name).
pub const ConnectionType = enum {
    none,
    wifi,
    ethernet,
    /// Mobile, VPN and other kinds; shown like a wired link.
    other,

    /// Reads NetworkManager's name for a connection type.
    pub fn parse(text: []const u8) ConnectionType {
        if (text.len == 0) return .none;
        if (std.mem.eql(u8, text, "802-11-wireless")) return .wifi;
        if (std.mem.eql(u8, text, "802-3-ethernet")) return .ethernet;
        return .other;
    }
};

/// How the machine is connected.
pub const Kind = enum { offline, ethernet, wifi };

/// One look at the network. Compared as a whole to see whether it changed.
pub const Reading = struct {
    kind: Kind = .offline,
    /// Wifi signal strength in percent; 0 unless `kind` is `.wifi`.
    strength: u8 = 0,

    /// Combines NetworkManager's `State`, the primary connection's kind and
    /// the access point's strength. Without a primary connection, or below
    /// "connected", the machine is offline whatever else is reported.
    pub fn from(state: u32, connection_type: ConnectionType, strength: u8) Reading {
        if (state < connected_state) return .{};
        return switch (connection_type) {
            .none => .{},
            .wifi => .{ .kind = .wifi, .strength = @min(strength, full_percent) },
            .ethernet, .other => .{ .kind = .ethernet },
        };
    }

    /// The Material Icons name that shows this reading.
    pub fn iconName(self: Reading) []const u8 {
        return switch (self.kind) {
            .offline => "signal_wifi_off",
            .ethernet => "lan",
            .wifi => wifiIconName(self.strength),
        };
    }

    /// Writes the log text: `wifi 70%`, `ethernet` or `offline`.
    pub fn text(self: Reading, buffer: *[text_capacity]u8) []const u8 {
        return switch (self.kind) {
            .offline => "offline",
            .ethernet => "ethernet",
            .wifi => std.fmt.bufPrint(buffer, "wifi {d}%", .{self.strength}) catch unreachable,
        };
    }
};

fn wifiIconName(strength: u8) []const u8 {
    if (strength >= strong_percent) return "wifi";
    if (strength >= good_percent) return "network_wifi_3_bar";
    if (strength >= weak_percent) return "network_wifi_2_bar";
    return "network_wifi_1_bar";
}

test "connection types are told apart" {
    try std.testing.expectEqual(ConnectionType.none, ConnectionType.parse(""));
    try std.testing.expectEqual(ConnectionType.wifi, ConnectionType.parse("802-11-wireless"));
    try std.testing.expectEqual(ConnectionType.ethernet, ConnectionType.parse("802-3-ethernet"));
    try std.testing.expectEqual(ConnectionType.other, ConnectionType.parse("vpn"));
}

test "a machine below connected or without a connection is offline" {
    try std.testing.expectEqual(Reading{}, Reading.from(20, .wifi, 80));
    try std.testing.expectEqual(Reading{}, Reading.from(70, .none, 80));
}

test "wifi keeps its strength and ethernet drops it" {
    try std.testing.expectEqual(Reading{ .kind = .wifi, .strength = 70 }, Reading.from(70, .wifi, 70));
    try std.testing.expectEqual(Reading{ .kind = .wifi, .strength = 100 }, Reading.from(70, .wifi, 200));
    try std.testing.expectEqual(Reading{ .kind = .ethernet }, Reading.from(70, .ethernet, 70));
}

test "the icon follows the kind and the strength" {
    const wifi = struct {
        fn at(strength: u8) []const u8 {
            return (Reading{ .kind = .wifi, .strength = strength }).iconName();
        }
    }.at;
    try std.testing.expectEqualStrings("wifi", wifi(strong_percent));
    try std.testing.expectEqualStrings("network_wifi_3_bar", wifi(strong_percent - 1));
    try std.testing.expectEqualStrings("network_wifi_2_bar", wifi(weak_percent));
    try std.testing.expectEqualStrings("network_wifi_1_bar", wifi(weak_percent - 1));
    try std.testing.expectEqualStrings("lan", (Reading{ .kind = .ethernet }).iconName());
    try std.testing.expectEqualStrings("signal_wifi_off", (Reading{}).iconName());
}

test "the log text names the connection" {
    var buffer: [text_capacity]u8 = undefined;
    try std.testing.expectEqualStrings("wifi 100%", (Reading{ .kind = .wifi, .strength = 100 }).text(&buffer));
    try std.testing.expectEqualStrings("ethernet", (Reading{ .kind = .ethernet }).text(&buffer));
    try std.testing.expectEqualStrings("offline", (Reading{}).text(&buffer));
}
