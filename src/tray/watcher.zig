// SPDX-License-Identifier: GPL-3.0-or-later
//! The `org.kde.StatusNotifierWatcher` service: the registry where tray items
//! and tray hosts announce themselves. The shell serves it only when no other
//! program already owns the name (see `host.zig`).

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const interface_module = @import("../dbus/interface.zig");
const ExportedObject = @import("../dbus/object.zig").ExportedObject;
const item_address = @import("item_address.zig");

const Interface = interface_module.Interface;
const log = std.log.scoped(.tray);

/// The well-known bus name of the watcher.
pub const watcher_name = "org.kde.StatusNotifierWatcher";
/// Where the watcher object lives.
pub const watcher_path = "/StatusNotifierWatcher";
/// The interface items and hosts talk to.
pub const watcher_interface = "org.kde.StatusNotifierWatcher";
/// What `ProtocolVersion` reports.
const protocol_version: i32 = 0;

/// Told when an item registers, so the host in the same process need not
/// wait for the bus to deliver the watcher's own signal.
pub const Listener = struct {
    context: ?*anyopaque,
    on_item_registered: *const fn (context: ?*anyopaque, address: item_address.ItemAddress) void,
};

/// The registry. Create with `create`, free with `destroy`.
pub const Watcher = struct {
    allocator: std.mem.Allocator,
    bus: Bus,
    listener: Listener,
    object: *ExportedObject,
    /// Registered items as `service/path`.
    item_names: std.ArrayList([:0]u8) = .empty,
    /// Bus names of registered hosts.
    host_names: std.ArrayList([:0]u8) = .empty,

    /// Serves the watcher object on `bus`. The caller must own
    /// `watcher_name` on that bus, and must call `destroy` before closing it.
    pub fn create(allocator: std.mem.Allocator, bus: Bus, listener: Listener) !*Watcher {
        const watcher = try allocator.create(Watcher);
        errdefer allocator.destroy(watcher);
        watcher.* = .{ .allocator = allocator, .bus = bus, .listener = listener, .object = undefined };
        watcher.object = try ExportedObject.create(allocator, bus, watcher_path, &watcher_interface_description, watcher);
        return watcher;
    }

    /// Stops serving and frees everything.
    pub fn destroy(self: *Watcher) void {
        self.object.destroy();
        freeNames(self.allocator, &self.item_names);
        freeNames(self.allocator, &self.host_names);
        self.allocator.destroy(self);
    }

    /// Records a host and announces it. Used by the host in this process,
    /// which has no need to call its own bus service.
    pub fn registerHost(self: *Watcher, name: []const u8) !void {
        if (indexOfName(self.host_names.items, name) != null) return;
        const copy = try self.allocator.dupeSentinel(u8, name, 0);
        errdefer self.allocator.free(copy);
        try self.host_names.append(self.allocator, copy);
        try self.emitNoArguments("StatusNotifierHostRegistered");
    }

    /// Drops every item and host that belongs to `service`, which left the
    /// bus, and announces each item's removal.
    pub fn forgetService(self: *Watcher, service: []const u8) !void {
        if (indexOfName(self.host_names.items, service)) |index| {
            self.allocator.free(self.host_names.orderedRemove(index));
            try self.emitNoArguments("StatusNotifierHostUnregistered");
        }
        var index: usize = 0;
        while (index < self.item_names.items.len) {
            const name = self.item_names.items[index];
            if (!std.mem.eql(u8, serviceOf(name), service)) {
                index += 1;
                continue;
            }
            _ = self.item_names.orderedRemove(index);
            defer self.allocator.free(name);
            try self.emitString("StatusNotifierItemUnregistered", name);
        }
    }

    fn registerItem(self: *Watcher, text: []const u8, sender: []const u8) !void {
        const address = item_address.parse(text, sender) orelse return error.InvalidArgs;
        const name = try item_address.format(self.allocator, address);
        errdefer self.allocator.free(name);
        if (indexOfName(self.item_names.items, name) != null) {
            self.allocator.free(name);
            return;
        }
        try self.item_names.append(self.allocator, name);
        try self.emitString("StatusNotifierItemRegistered", name);
        self.listener.on_item_registered(self.listener.context, address);
    }

    fn emitNoArguments(self: *Watcher, signal_name: [:0]const u8) !void {
        const signal = try self.object.newSignal(signal_name);
        defer signal.unref();
        try self.bus.send(signal);
    }

    fn emitString(self: *Watcher, signal_name: [:0]const u8, text: [:0]const u8) !void {
        const signal = try self.object.newSignal(signal_name);
        defer signal.unref();
        try signal.appendString(text);
        try self.bus.send(signal);
    }
};

fn freeNames(allocator: std.mem.Allocator, names: *std.ArrayList([:0]u8)) void {
    for (names.items) |name| allocator.free(name);
    names.deinit(allocator);
}

fn indexOfName(names: []const [:0]u8, wanted: []const u8) ?usize {
    for (names, 0..) |name, index| {
        if (std.mem.eql(u8, name, wanted)) return index;
    }
    return null;
}

// The bus name part of a stored `service/path`.
fn serviceOf(name: []const u8) []const u8 {
    const slash_index = std.mem.indexOfScalar(u8, name, '/') orelse return name;
    return name[0..slash_index];
}

fn fromContext(context: ?*anyopaque) *Watcher {
    return @ptrCast(@alignCast(context.?));
}

fn handleRegisterItem(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    const text = try call.readString();
    try fromContext(context).registerItem(text, call.sender() orelse return error.InvalidArgs);
}

fn handleRegisterHost(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    try fromContext(context).registerHost(try call.readString());
}

fn getItems(context: ?*anyopaque, value: Message) anyerror!void {
    try value.openContainer(.array, "s");
    for (fromContext(context).item_names.items) |name| try value.appendString(name);
    try value.closeContainer();
}

fn getHostRegistered(context: ?*anyopaque, value: Message) anyerror!void {
    try value.appendBool(fromContext(context).host_names.items.len > 0);
}

fn getProtocolVersion(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendInt32(protocol_version);
}

const watcher_interface_description: Interface = .{
    .name = watcher_interface,
    .methods = &.{
        .{ .name = "RegisterStatusNotifierItem", .in_signature = "s", .handler = handleRegisterItem },
        .{ .name = "RegisterStatusNotifierHost", .in_signature = "s", .handler = handleRegisterHost },
    },
    .properties = &.{
        .{ .name = "RegisteredStatusNotifierItems", .signature = "as", .get = getItems },
        .{ .name = "IsStatusNotifierHostRegistered", .signature = "b", .get = getHostRegistered },
        .{ .name = "ProtocolVersion", .signature = "i", .get = getProtocolVersion },
    },
    .signals = &.{
        .{ .name = "StatusNotifierItemRegistered", .signature = "s" },
        .{ .name = "StatusNotifierItemUnregistered", .signature = "s" },
        .{ .name = "StatusNotifierHostRegistered" },
        .{ .name = "StatusNotifierHostUnregistered" },
    },
};

test "serviceOf cuts at the first slash" {
    try std.testing.expectEqualStrings(":1.4", serviceOf(":1.4/StatusNotifierItem"));
    try std.testing.expectEqualStrings("name", serviceOf("name"));
}
