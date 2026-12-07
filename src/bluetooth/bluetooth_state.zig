// SPDX-License-Identifier: GPL-3.0-or-later
//! What the bar knows about bluetooth: whether the adapter is on, how many
//! devices are connected, and which icon and log line show that. No D-Bus
//! here, so it can be tested alone.

const std = @import("std");

/// Room for the longest log text, "255 connected".
pub const text_capacity = 16;

/// One look at bluetooth. Compared as a whole to see whether it changed.
pub const Reading = struct {
    /// True while some adapter is powered. Without BlueZ it stays false.
    powered: bool = false,
    /// Devices with `Connected` set; only counted while powered.
    connected: u8 = 0,

    /// Combines the adapter power with the number of connected devices. A
    /// device cannot be connected through an adapter that is off.
    pub fn from(powered: bool, connected_count: usize) Reading {
        if (!powered) return .{};
        return .{ .powered = true, .connected = @intCast(@min(connected_count, std.math.maxInt(u8))) };
    }

    /// The Material Icons name that shows this reading.
    pub fn iconName(self: Reading) []const u8 {
        if (!self.powered) return "bluetooth_disabled";
        if (self.connected > 0) return "bluetooth_connected";
        return "bluetooth";
    }

    /// Writes the log text: `off`, `on` or `<n> connected`.
    pub fn text(self: Reading, buffer: *[text_capacity]u8) []const u8 {
        if (!self.powered) return "off";
        if (self.connected == 0) return "on";
        return std.fmt.bufPrint(buffer, "{d} connected", .{self.connected}) catch unreachable;
    }
};

/// The longest device name kept, in bytes.
pub const name_capacity = 32;
/// How many paired devices the card lists.
pub const listed_count = 5;

/// What kind of device it is, from BlueZ's `Icon` hint, for the list icon.
pub const DeviceKind = enum {
    other,
    headphones,
    keyboard,
    mouse,
    phone,

    /// Reads the freedesktop icon hint BlueZ gives, such as `audio-headset`.
    pub fn fromHint(hint: []const u8) DeviceKind {
        if (std.mem.startsWith(u8, hint, "audio-")) return .headphones;
        if (std.mem.eql(u8, hint, "input-keyboard")) return .keyboard;
        if (std.mem.eql(u8, hint, "input-mouse")) return .mouse;
        if (std.mem.eql(u8, hint, "phone")) return .phone;
        return .other;
    }

    /// The Material Icons name that shows this kind.
    pub fn iconName(self: DeviceKind) []const u8 {
        return switch (self) {
            .other => "bluetooth",
            .headphones => "headphones",
            .keyboard => "keyboard",
            .mouse => "mouse",
            .phone => "smartphone",
        };
    }
};

/// One paired device as the card shows it. Plain data, so a whole list can
/// be compared to see whether the card must be drawn again.
pub const Device = struct {
    name_bytes: [name_capacity]u8 = @splat(0),
    name_len: u8 = 0,
    connected: bool = false,
    kind: DeviceKind = .other,

    /// Stores `text`, cut to `name_capacity` bytes.
    pub fn setName(self: *Device, text: []const u8) void {
        const len = @min(text.len, name_capacity);
        @memcpy(self.name_bytes[0..len], text[0..len]);
        self.name_len = @intCast(len);
    }

    /// The device's name.
    pub fn name(self: *const Device) []const u8 {
        return self.name_bytes[0..self.name_len];
    }
};

/// The bluetooth state the popout draws.
pub const Details = struct {
    /// True when the machine has a bluetooth adapter.
    available: bool = false,
    powered: bool = false,
    count: u8 = 0,
    devices: [listed_count]Device = @splat(.{}),

    /// The paired devices to list.
    pub fn list(self: *const Details) []const Device {
        return self.devices[0..self.count];
    }
};

test "device hints pick an icon" {
    try std.testing.expectEqual(DeviceKind.headphones, DeviceKind.fromHint("audio-headset"));
    try std.testing.expectEqual(DeviceKind.keyboard, DeviceKind.fromHint("input-keyboard"));
    try std.testing.expectEqual(DeviceKind.other, DeviceKind.fromHint("computer"));
    try std.testing.expectEqualStrings("smartphone", DeviceKind.phone.iconName());
}

test "a long device name is cut" {
    var device = Device{};
    device.setName("0123456789012345678901234567890123456789");
    try std.testing.expectEqual(@as(usize, name_capacity), device.name().len);
}

test "an adapter that is off shows nothing connected" {
    try std.testing.expectEqual(Reading{}, Reading.from(false, 3));
}

test "the count of connected devices is kept and capped" {
    try std.testing.expectEqual(Reading{ .powered = true, .connected = 2 }, Reading.from(true, 2));
    try std.testing.expectEqual(@as(u8, 255), Reading.from(true, 1000).connected);
}

test "the icon follows power and connections" {
    try std.testing.expectEqualStrings("bluetooth_disabled", (Reading{}).iconName());
    try std.testing.expectEqualStrings("bluetooth", (Reading{ .powered = true }).iconName());
    try std.testing.expectEqualStrings("bluetooth_connected", (Reading{ .powered = true, .connected = 1 }).iconName());
}

test "the log text names the state" {
    var buffer: [text_capacity]u8 = undefined;
    try std.testing.expectEqualStrings("off", (Reading{}).text(&buffer));
    try std.testing.expectEqualStrings("on", (Reading{ .powered = true }).text(&buffer));
    try std.testing.expectEqualStrings("2 connected", (Reading{ .powered = true, .connected = 2 }).text(&buffer));
}
