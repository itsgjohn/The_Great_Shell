// SPDX-License-Identifier: GPL-3.0-or-later
//! Follows UPower's display device on the system bus: one `GetAll` for the
//! start state, then `PropertiesChanged`. Logs one line per change.

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const callbacks = @import("../dbus/callbacks.zig");
const properties = @import("../dbus/properties.zig");
const battery_state = @import("battery_state.zig");

const Reading = battery_state.Reading;
const log = std.log.scoped(.battery);

/// UPower's well-known name and the device that sums up all batteries.
const service = "org.freedesktop.UPower";
const display_device_path = "/org/freedesktop/UPower/devices/DisplayDevice";
const device_interface = "org.freedesktop.UPower.Device";

/// The battery reading, kept up to date from the bus. On the heap because
/// the bus calls back into it; make with `start`, free with `stop`.
pub const UPowerReader = struct {
    allocator: std.mem.Allocator,
    match: *callbacks.Match,
    listener: properties.Listener,
    /// The reading being assembled and the last one that was logged.
    incoming: Reading = .{},
    reading: Reading = .{},
    /// Set when `reading` changed since `takeChanged`.
    changed: bool = false,

    /// Reads the display device on `bus` and follows it. Without UPower the
    /// reading stays absent, which hides the module (logged once). The bus
    /// stays the caller's; stop the reader before closing it.
    pub fn start(allocator: std.mem.Allocator, bus: Bus) !*UPowerReader {
        const self = try allocator.create(UPowerReader);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .match = undefined,
            .listener = .{ .context = self, .onProperty = onProperty, .onDone = onDone },
        };
        // Watch first, so a change between the read and the match is not lost.
        self.match = try properties.watch(allocator, bus, service, display_device_path, device_interface, &self.listener);
        errdefer self.match.remove();
        properties.readAll(bus, service, display_device_path, device_interface, &self.listener) catch |err| {
            log.info("battery: no UPower ({s}), the module stays hidden", .{@errorName(err)});
        };
        return self;
    }

    /// Stops following the bus and frees the reader.
    pub fn stop(self: *UPowerReader) void {
        self.match.remove();
        self.allocator.destroy(self);
    }

    /// Returns whether the reading changed since the last call.
    pub fn takeChanged(self: *UPowerReader) bool {
        defer self.changed = false;
        return self.changed;
    }

    fn onProperty(context: ?*anyopaque, name: []const u8, value: Message) void {
        const self: *UPowerReader = @ptrCast(@alignCast(context.?));
        // A value of an unexpected type is skipped: the service is not ours.
        if (std.mem.eql(u8, name, "IsPresent")) self.incoming.present = value.readBool() catch return;
        if (std.mem.eql(u8, name, "Percentage")) self.incoming.percent = Reading.percentFrom(value.readDouble() catch return);
        if (std.mem.eql(u8, name, "State")) self.incoming.state = @fromBackingInt(@intCast(value.readUint32() catch return));
        if (std.mem.eql(u8, name, "TimeToEmpty")) self.incoming.time_to_empty_seconds = value.readInt64() catch return;
        if (std.mem.eql(u8, name, "TimeToFull")) self.incoming.time_to_full_seconds = value.readInt64() catch return;
    }

    fn onDone(context: ?*anyopaque) void {
        const self: *UPowerReader = @ptrCast(@alignCast(context.?));
        if (std.meta.eql(self.incoming, self.reading)) return;
        const looked_the_same = self.incoming.looksLike(self.reading);
        self.reading = self.incoming;
        self.changed = true;
        // New estimates arrive often; only what the bar shows is logged.
        if (looked_the_same) return;
        if (self.reading.present) {
            log.info("battery: {d}% {s}", .{ self.reading.percent, self.reading.state.label() });
        } else {
            log.info("battery: none", .{});
        }
    }
};

const testing = std.testing;
const test_bus_module = @import("../dbus/test_bus.zig");

test "a missing UPower leaves the battery absent" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();

    const reader = try UPowerReader.start(testing.allocator, bus);
    defer reader.stop();

    try testing.expect(!reader.reading.present);
    try testing.expect(!reader.takeChanged());
}
