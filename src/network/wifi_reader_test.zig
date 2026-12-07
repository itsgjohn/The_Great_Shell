// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests of `wifi_reader.zig`.

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const WifiReader = @import("wifi_reader.zig").WifiReader;

const testing = std.testing;
const test_bus_module = @import("../dbus/test_bus.zig");

test "a missing NetworkManager leaves the wifi unavailable" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();

    const reader = try WifiReader.start(testing.allocator, bus);
    defer reader.stop();

    try testing.expect(!reader.details.available);
    try testing.expect(!reader.takeChanged());
    // Nothing to join, so a click does nothing either.
    reader.activate(0);
}
