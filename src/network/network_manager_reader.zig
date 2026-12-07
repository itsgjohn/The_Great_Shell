// SPDX-License-Identifier: GPL-3.0-or-later
//! Follows NetworkManager on the system bus: the manager's `State`,
//! `PrimaryConnection` and `PrimaryConnectionType`, and for wifi the
//! `Strength` of the access point the primary connection uses. One `GetAll`
//! for each start state, then `PropertiesChanged`. Logs one line per change.

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const callbacks = @import("../dbus/callbacks.zig");
const properties = @import("../dbus/properties.zig");
const network_state = @import("network_state.zig");
const PathBuffer = @import("path_buffer.zig").PathBuffer;

const Reading = network_state.Reading;
const ConnectionType = network_state.ConnectionType;
const log = std.log.scoped(.network);

const service = "org.freedesktop.NetworkManager";
const manager_path = "/org/freedesktop/NetworkManager";
const manager_interface = "org.freedesktop.NetworkManager";
const active_interface = "org.freedesktop.NetworkManager.Connection.Active";
const access_point_interface = "org.freedesktop.NetworkManager.AccessPoint";
/// The network reading, kept up to date from the bus. On the heap because
/// the bus calls back into it; make with `start`, free with `stop`.
pub const NetworkManagerReader = struct {
    allocator: std.mem.Allocator,
    bus: Bus,
    listener: properties.Listener,
    manager_match: *callbacks.Match,
    /// Follows the access point; null while the primary connection is not wifi.
    access_point_match: ?*callbacks.Match = null,
    manager_state: u32 = 0,
    connection_type: ConnectionType = .none,
    primary: PathBuffer = .{},
    access_point: PathBuffer = .{},
    strength: u8 = 0,
    /// Set when the primary connection changed and the access point must be
    /// looked up again. Done outside the signal callback, which must not call.
    access_point_stale: bool = false,
    /// False until the first reading was logged.
    published: bool = false,
    /// The last reading logged.
    reading: Reading = .{},
    /// Set when `reading` changed since `takeChanged`.
    changed: bool = false,

    /// Reads the manager on `bus` and follows it. Without NetworkManager the
    /// reading stays offline (logged once). The bus stays the caller's; stop
    /// the reader before closing it.
    pub fn start(allocator: std.mem.Allocator, bus: Bus) !*NetworkManagerReader {
        const self = try allocator.create(NetworkManagerReader);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .bus = bus,
            .listener = .{ .context = self, .onProperty = onProperty, .onDone = onDone },
            .manager_match = undefined,
        };
        // Watch first, so a change between the read and the match is not lost.
        self.manager_match = try properties.watch(allocator, bus, service, manager_path, manager_interface, &self.listener);
        errdefer self.manager_match.remove();
        properties.readAll(bus, service, manager_path, manager_interface, &self.listener) catch |err| {
            log.info("network: no NetworkManager ({s}), showing offline", .{@errorName(err)});
            self.published = true;
            return self;
        };
        self.access_point_stale = true;
        _ = self.takeChanged();
        return self;
    }

    /// Stops following the bus and frees the reader.
    pub fn stop(self: *NetworkManagerReader) void {
        self.dropAccessPoint();
        self.manager_match.remove();
        self.allocator.destroy(self);
    }

    /// Returns whether the reading changed since the last call. Looks the
    /// access point up again first when the primary connection moved.
    pub fn takeChanged(self: *NetworkManagerReader) bool {
        if (self.access_point_stale) self.followAccessPoint();
        self.publish();
        defer self.changed = false;
        return self.changed;
    }

    fn publish(self: *NetworkManagerReader) void {
        const next = Reading.from(self.manager_state, self.connection_type, self.strength);
        if (self.published and std.meta.eql(next, self.reading)) return;
        self.published = true;
        self.reading = next;
        self.changed = true;
        var buffer: [network_state.text_capacity]u8 = undefined;
        log.info("network: {s}", .{next.text(&buffer)});
    }

    fn dropAccessPoint(self: *NetworkManagerReader) void {
        if (self.access_point_match) |match| match.remove();
        self.access_point_match = null;
        self.access_point.clear();
        self.strength = 0;
    }

    // Finds the access point of the primary connection when it is wifi and
    // follows its strength.
    fn followAccessPoint(self: *NetworkManagerReader) void {
        self.access_point_stale = false;
        self.dropAccessPoint();
        if (self.connection_type != .wifi or !self.primary.isObject()) return;
        properties.readAll(self.bus, service, self.primary.slice(), active_interface, &self.listener) catch |err| {
            log.info("network: cannot read the connection ({s})", .{@errorName(err)});
            return;
        };
        if (!self.access_point.isObject()) return;
        const path = self.access_point.slice();
        self.access_point_match = properties.watch(self.allocator, self.bus, service, path, access_point_interface, &self.listener) catch |err| {
            log.warn("network: cannot follow the access point: {s}", .{@errorName(err)});
            return;
        };
        properties.readAll(self.bus, service, path, access_point_interface, &self.listener) catch |err| {
            log.info("network: cannot read the access point ({s})", .{@errorName(err)});
        };
    }

    // The manager, the active connection and the access point have distinct
    // property names, so one listener serves all three.
    fn onProperty(context: ?*anyopaque, name: []const u8, value: Message) void {
        const self: *NetworkManagerReader = @ptrCast(@alignCast(context.?));
        // A value of an unexpected type is skipped: the service is not ours.
        if (std.mem.eql(u8, name, "State")) self.manager_state = value.readUint32() catch return;
        if (std.mem.eql(u8, name, "Strength")) self.strength = value.readByte() catch return;
        if (std.mem.eql(u8, name, "SpecificObject")) self.access_point.set(value.readObjectPath() catch return);
        if (std.mem.eql(u8, name, "PrimaryConnectionType")) {
            self.connection_type = ConnectionType.parse(value.readString() catch return);
            self.access_point_stale = true;
        }
        if (std.mem.eql(u8, name, "PrimaryConnection")) {
            self.primary.set(value.readObjectPath() catch return);
            self.access_point_stale = true;
        }
    }

    fn onDone(_: ?*anyopaque) void {
        // Nothing to do per group: `takeChanged` looks at the result once the
        // bus has finished processing.
    }
};

const testing = std.testing;
const test_bus_module = @import("../dbus/test_bus.zig");

test "a missing NetworkManager leaves the network offline" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();

    const reader = try NetworkManagerReader.start(testing.allocator, bus);
    defer reader.stop();

    try testing.expectEqual(Reading{}, reader.reading);
    try testing.expect(!reader.takeChanged());
}
