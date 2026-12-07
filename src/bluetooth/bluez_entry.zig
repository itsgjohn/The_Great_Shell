// SPDX-License-Identifier: GPL-3.0-or-later
//! The objects `bluez_reader.zig` keeps for each BlueZ adapter and device, and
//! the sorted list of paired devices built from them.

const std = @import("std");
const Message = @import("../dbus/message.zig").Message;
const bluetooth_state = @import("bluetooth_state.zig");

/// The two kinds of BlueZ object the reading depends on.
pub const Kind = enum { adapter, device };

/// One adapter or device. `on` is `Powered` for an adapter and `Connected`
/// for a device.
pub const Entry = struct {
    kind: Kind,
    on: bool = false,
    /// Devices only: the card lists paired ones.
    paired: bool = false,
    /// Devices only: the name and icon kind the card shows.
    info: bluetooth_state.Device = .{},

    // Takes the device properties the card shows; a value of an unexpected
    // type is skipped, as the service is not ours.
    pub fn takeDeviceProperty(self: *Entry, name: []const u8, value: Message) void {
        if (std.mem.eql(u8, name, "Connected")) self.on = value.readBool() catch return;
        if (std.mem.eql(u8, name, "Paired")) self.paired = value.readBool() catch return;
        if (std.mem.eql(u8, name, "Alias")) self.info.setName(value.readString() catch return);
        if (std.mem.eql(u8, name, "Icon")) self.info.kind = bluetooth_state.DeviceKind.fromHint(value.readString() catch return);
    }
};

/// A paired device found while building the list.
pub const Listed = struct {
    path: []const u8,
    entry: *const Entry,

    pub fn comesBefore(_: void, left: Listed, right: Listed) bool {
        return std.mem.lessThan(u8, left.path, right.path);
    }
};

/// Paired devices looked at before the first few are listed.
pub const candidate_capacity = 32;
