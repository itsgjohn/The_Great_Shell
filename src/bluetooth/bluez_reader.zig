// SPDX-License-Identifier: GPL-3.0-or-later
//! Follows BlueZ on the system bus: whether an adapter is powered
//! (`Adapter1.Powered`) and how many devices are connected
//! (`Device1.Connected`). One `GetManagedObjects` for the start state, then
//! `InterfacesAdded`, `InterfacesRemoved` and `PropertiesChanged`. Logs one
//! line per change.

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const callbacks = @import("../dbus/callbacks.zig");
const properties = @import("../dbus/properties.zig");
const bluetooth_state = @import("bluetooth_state.zig");
const PathBuffer = @import("../network/path_buffer.zig").PathBuffer;

const bluez_entry = @import("bluez_entry.zig");
const Kind = bluez_entry.Kind;
const Entry = bluez_entry.Entry;
const Listed = bluez_entry.Listed;
const candidate_capacity = bluez_entry.candidate_capacity;
const Reading = bluetooth_state.Reading;
const Details = bluetooth_state.Details;
const log = std.log.scoped(.bluetooth);

const service = "org.bluez";
const root_path = "/";
const object_manager_interface = "org.freedesktop.DBus.ObjectManager";
const adapter_interface = "org.bluez.Adapter1";
const device_interface = "org.bluez.Device1";
const properties_interface = "org.freedesktop.DBus.Properties";

// Property changes of any object under BlueZ's tree; the interface inside
// the signal says whether it is an adapter or a device.
const changes_rule = "type='signal',sender='org.bluez',path_namespace='/org/bluez'," ++
    "interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'";
// Objects coming and going: both signals come from the root object.
const objects_rule = "type='signal',sender='org.bluez',path='/'," ++
    "interface='org.freedesktop.DBus.ObjectManager'";

fn kindOf(interface: []const u8) ?Kind {
    if (std.mem.eql(u8, interface, adapter_interface)) return .adapter;
    if (std.mem.eql(u8, interface, device_interface)) return .device;
    return null;
}

/// The bluetooth reading, kept up to date from the bus. On the heap because
/// the bus calls back into it; make with `start`, free with `stop`.
pub const BluezReader = struct {
    allocator: std.mem.Allocator,
    bus: Bus,
    listener: properties.Listener,
    changes_match: *callbacks.Match,
    objects_match: *callbacks.Match,
    /// Adapters and devices by object path; the keys are owned.
    entries: std.StringHashMapUnmanaged(Entry) = .empty,
    /// The entry whose properties are being delivered right now.
    current: ?*Entry = null,
    /// False until the first reading was logged.
    published: bool = false,
    /// The last reading logged.
    reading: Reading = .{},
    /// What the bluetooth card shows.
    details: Details = .{},
    /// The bus paths of the listed devices, so a click can reach one.
    device_paths: [bluetooth_state.listed_count]PathBuffer = @splat(.{}),
    adapter_path: PathBuffer = .{},
    /// Set when `reading` or `details` changed since `takeChanged`.
    changed: bool = false,

    /// Reads BlueZ on `bus` and follows it. Without BlueZ the reading stays
    /// off (logged once) and the reader still notices BlueZ appearing. The
    /// bus stays the caller's; stop the reader before closing it.
    pub fn start(allocator: std.mem.Allocator, bus: Bus) !*BluezReader {
        const self = try allocator.create(BluezReader);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .bus = bus,
            .listener = .{ .context = self, .onProperty = onProperty, .onDone = onDone },
            .changes_match = undefined,
            .objects_match = undefined,
        };
        // Watch first, so a change between the read and the match is not lost.
        self.changes_match = try callbacks.addMatch(allocator, bus, changes_rule, onPropertiesChanged, self);
        errdefer self.changes_match.remove();
        self.objects_match = try callbacks.addMatch(allocator, bus, objects_rule, onObjectsChanged, self);
        errdefer self.objects_match.remove();
        errdefer self.freeEntries();
        self.readManagedObjects(bus) catch |err| {
            log.info("bluetooth: no BlueZ ({s}), showing off", .{@errorName(err)});
            self.published = true;
            return self;
        };
        _ = self.takeChanged();
        return self;
    }

    /// Stops following the bus and frees the reader.
    pub fn stop(self: *BluezReader) void {
        self.changes_match.remove();
        self.objects_match.remove();
        self.freeEntries();
        self.allocator.destroy(self);
    }

    /// Returns whether the reading changed since the last call.
    pub fn takeChanged(self: *BluezReader) bool {
        self.publish();
        defer self.changed = false;
        return self.changed;
    }

    fn publish(self: *BluezReader) void {
        self.publishDetails();
        const next = self.currentReading();
        if (self.published and std.meta.eql(next, self.reading)) return;
        self.published = true;
        self.reading = next;
        self.changed = true;
        var buffer: [bluetooth_state.text_capacity]u8 = undefined;
        log.info("bluetooth: {s}", .{next.text(&buffer)});
    }

    // Rebuilds the card's details; the log stays quiet, only `reading` logs.
    fn publishDetails(self: *BluezReader) void {
        var next = Details{};
        var candidates: [candidate_capacity]Listed = undefined;
        var candidate_count: usize = 0;
        var entries = self.entries.iterator();
        while (entries.next()) |item| {
            const entry = item.value_ptr;
            if (entry.kind == .adapter) {
                next.available = true;
                next.powered = next.powered or entry.on;
                self.adapter_path.set(item.key_ptr.*);
            } else if (entry.paired and candidate_count < candidate_capacity) {
                candidates[candidate_count] = .{ .path = item.key_ptr.*, .entry = entry };
                candidate_count += 1;
            }
        }
        // Hash order changes as devices come and go; paths keep the list still.
        std.mem.sort(Listed, candidates[0..candidate_count], {}, Listed.comesBefore);
        const count = @min(candidate_count, bluetooth_state.listed_count);
        for (candidates[0..count], 0..) |candidate, index| {
            next.devices[index] = candidate.entry.info;
            next.devices[index].connected = candidate.entry.on;
            self.device_paths[index].set(candidate.path);
        }
        next.count = @intCast(count);
        if (std.meta.eql(next, self.details)) return;
        self.details = next;
        self.changed = true;
    }

    /// Switches the adapter on or off. BlueZ answers with a property change,
    /// which updates the details.
    pub fn setPowered(self: *BluezReader, on: bool) void {
        if (!self.adapter_path.isObject()) return;
        log.info("bluetooth: set power {s}", .{if (on) "on" else "off"});
        self.callSetPowered(on) catch |err| {
            log.warn("bluetooth: cannot set power: {s}", .{@errorName(err)});
        };
    }

    fn callSetPowered(self: *BluezReader, on: bool) !void {
        const call = try self.bus.newMethodCall(service, self.adapter_path.slice(), properties_interface, "Set");
        defer call.unref();
        try call.appendString(adapter_interface);
        try call.appendString("Powered");
        try call.openContainer(.variant, "b");
        try call.appendBool(on);
        try call.closeContainer();
        try callbacks.callAsync(self.allocator, self.bus, call, onReply, null);
    }

    /// Connects listed device `index`, or disconnects it when it is
    /// connected. Pairing and scanning are not offered.
    pub fn toggleDevice(self: *BluezReader, index: usize) void {
        if (index >= self.details.count) return;
        const device = &self.details.devices[index];
        const member: [:0]const u8 = if (device.connected) "Disconnect" else "Connect";
        log.info("bluetooth: {s} {s}", .{ member, device.name() });
        self.callDevice(self.device_paths[index].slice(), member) catch |err| {
            log.warn("bluetooth: cannot {s}: {s}", .{ member, @errorName(err) });
        };
    }

    fn callDevice(self: *BluezReader, path: [:0]const u8, member: [:0]const u8) !void {
        const call = try self.bus.newMethodCall(service, path, device_interface, member);
        defer call.unref();
        try callbacks.callAsync(self.allocator, self.bus, call, onReply, null);
    }

    // The reply handler needs no state, so a reply after `stop` is safe.
    fn onReply(_: ?*anyopaque, reply: Message) void {
        const name = reply.errorName() orelse return;
        log.warn("bluetooth: request refused: {s}", .{name});
    }

    fn currentReading(self: *const BluezReader) Reading {
        var powered = false;
        var connected: usize = 0;
        var values = self.entries.valueIterator();
        while (values.next()) |entry| {
            if (!entry.on) continue;
            switch (entry.kind) {
                .adapter => powered = true,
                .device => connected += 1,
            }
        }
        return Reading.from(powered, connected);
    }

    fn freeEntries(self: *BluezReader) void {
        var keys = self.entries.keyIterator();
        while (keys.next()) |key| self.allocator.free(key.*);
        self.entries.deinit(self.allocator);
        self.entries = .empty;
    }

    // Finds or adds the entry for `path`. Null when out of memory, which is
    // logged; that object is then missing from the reading.
    fn upsert(self: *BluezReader, path: []const u8, kind: Kind) ?*Entry {
        if (self.entries.getPtr(path)) |entry| return entry;
        const key = self.allocator.dupe(u8, path) catch return self.outOfMemory();
        self.entries.put(self.allocator, key, .{ .kind = kind }) catch {
            self.allocator.free(key);
            return self.outOfMemory();
        };
        return self.entries.getPtr(key);
    }

    fn outOfMemory(_: *BluezReader) ?*Entry {
        log.warn("bluetooth: out of memory, an object is missing", .{});
        return null;
    }

    fn remove(self: *BluezReader, path: []const u8) void {
        const removed = self.entries.fetchRemove(path) orelse return;
        self.allocator.free(removed.key);
    }

    fn readManagedObjects(self: *BluezReader, bus: Bus) !void {
        const request = try bus.newMethodCall(service, root_path, object_manager_interface, "GetManagedObjects");
        defer request.unref();
        const reply = try bus.call(request);
        defer reply.unref();
        if (!try reply.enterContainer(.array, "{oa{sa{sv}}}")) return;
        while (try reply.enterContainer(.dict_entry, "oa{sa{sv}}")) {
            const path = try reply.readObjectPath();
            try self.readInterfaces(reply, path);
            try reply.exitContainer();
        }
        try reply.exitContainer();
    }

    // Reads an `a{sa{sv}}` of the object `path`, keeping the interfaces the
    // reading needs.
    fn readInterfaces(self: *BluezReader, message: Message, path: []const u8) !void {
        if (!try message.enterContainer(.array, "{sa{sv}}")) return;
        defer self.current = null;
        while (try message.enterContainer(.dict_entry, "sa{sv}")) {
            const interface = try message.readString();
            if (kindOf(interface)) |kind| {
                self.current = self.upsert(path, kind);
                try properties.deliver(message, &self.listener);
            }
            // Leaving skips an interface that was not read.
            try message.exitContainer();
        }
        try message.exitContainer();
    }

    fn onPropertiesChanged(context: ?*anyopaque, message: Message) void {
        const self: *BluezReader = @ptrCast(@alignCast(context.?));
        const interface = message.readString() catch return;
        const kind = kindOf(interface) orelse return;
        const path = message.path() orelse return;
        self.current = self.upsert(path, kind);
        defer self.current = null;
        // A malformed signal is not ours to repair; the next one will do.
        properties.deliver(message, &self.listener) catch return;
    }

    fn onObjectsChanged(context: ?*anyopaque, message: Message) void {
        const self: *BluezReader = @ptrCast(@alignCast(context.?));
        const member = message.member() orelse return;
        const path = message.readObjectPath() catch return;
        if (std.mem.eql(u8, member, "InterfacesAdded")) {
            self.readInterfaces(message, path) catch return;
        } else if (std.mem.eql(u8, member, "InterfacesRemoved")) {
            self.removeInterfaces(message, path) catch return;
        }
    }

    // An object that loses its adapter or device interface no longer counts.
    fn removeInterfaces(self: *BluezReader, message: Message, path: []const u8) !void {
        _ = try message.enterContainer(.array, "s");
        while (try message.nextArrayString()) |interface| {
            if (kindOf(interface) != null) self.remove(path);
        }
    }

    fn onProperty(context: ?*anyopaque, name: []const u8, value: Message) void {
        const self: *BluezReader = @ptrCast(@alignCast(context.?));
        const entry = self.current orelse return;
        switch (entry.kind) {
            // A value of an unexpected type is skipped: the service is not ours.
            .adapter => if (std.mem.eql(u8, name, "Powered")) {
                entry.on = value.readBool() catch return;
            },
            .device => entry.takeDeviceProperty(name, value),
        }
    }

    fn onDone(_: ?*anyopaque) void {
        // Nothing to do per group: `takeChanged` looks at the result once the
        // bus has finished processing.
    }
};

const testing = std.testing;
const test_bus_module = @import("../dbus/test_bus.zig");

test "a missing BlueZ leaves bluetooth off" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();

    const reader = try BluezReader.start(testing.allocator, bus);
    defer reader.stop();

    try testing.expectEqual(Reading{}, reader.reading);
    try testing.expect(!reader.takeChanged());
}

test "powered adapters and connected devices make the reading" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();
    const reader = try BluezReader.start(testing.allocator, bus);
    defer reader.stop();
    _ = reader.takeChanged();

    reader.upsert("/org/bluez/hci0", .adapter).?.on = true;
    reader.upsert("/org/bluez/hci0/dev_1", .device).?.on = true;
    reader.upsert("/org/bluez/hci0/dev_2", .device).?.on = false;
    try testing.expect(reader.takeChanged());
    try testing.expectEqual(Reading{ .powered = true, .connected = 1 }, reader.reading);

    reader.remove("/org/bluez/hci0/dev_1");
    try testing.expect(reader.takeChanged());
    try testing.expectEqual(Reading{ .powered = true }, reader.reading);
    try testing.expect(!reader.takeChanged());
}

test "only paired devices are listed, in path order" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();
    const reader = try BluezReader.start(testing.allocator, bus);
    defer reader.stop();
    _ = reader.takeChanged();

    reader.upsert("/org/bluez/hci0", .adapter).?.on = true;
    const second = reader.upsert("/org/bluez/hci0/dev_2", .device).?;
    second.paired = true;
    second.info.setName("Second");
    const first = reader.upsert("/org/bluez/hci0/dev_1", .device).?;
    first.paired = true;
    first.on = true;
    first.info.setName("First");
    _ = reader.upsert("/org/bluez/hci0/dev_3", .device).?.info.setName("Unpaired");

    try testing.expect(reader.takeChanged());
    try testing.expect(reader.details.available and reader.details.powered);
    try testing.expectEqual(@as(u8, 2), reader.details.count);
    try testing.expectEqualStrings("First", reader.details.devices[0].name());
    try testing.expect(reader.details.devices[0].connected);
    try testing.expectEqualStrings("/org/bluez/hci0/dev_2", reader.device_paths[1].slice());
    try testing.expect(!reader.takeChanged());
}
