// SPDX-License-Identifier: GPL-3.0-or-later
//! The tray host: connects to the watcher (serving it ourselves when nobody
//! else does), keeps `TrayState` in step with the items that register and
//! leave, and re-reads an item's properties when it says they changed.
//!
//! Everything runs from `Bus.process` in the event loop; nothing here blocks
//! or polls.

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const callbacks = @import("../dbus/callbacks.zig");
const item_address = @import("item_address.zig");
const item_reader = @import("item_reader.zig");
const tray_state = @import("tray_state.zig");
const watcher_module = @import("watcher.zig");

const Watcher = watcher_module.Watcher;
const TrayState = tray_state.TrayState;
const log = std.log.scoped(.tray);

const host_name_prefix = "org.kde.StatusNotifierHost-";
const host_name_buffer_size = 64;
const properties_interface = "org.freedesktop.DBus.Properties";
const name_owner_rule = "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged'";
const item_signal_rule = "type='signal',interface='org.kde.StatusNotifierItem'";
const watcher_signal_rule = "type='signal',interface='org.kde.StatusNotifierWatcher'";

/// The signals an item sends when a property changed. Each makes us re-read.
const item_change_signals = [_][]const u8{ "NewIcon", "NewAttentionIcon", "NewStatus", "NewTitle", "NewIconThemePath" };

// One property read in flight. Tracked by the host so `stop` can free it if
// the reply never comes.
const Refresh = struct {
    host: *Host,
    service: []u8,
    path: []u8,
};

/// The tray's bus side. Create with `start`, free with `stop`.
pub const Host = struct {
    allocator: std.mem.Allocator,
    bus: Bus,
    state: TrayState,
    /// Set when this process owns the watcher name.
    watcher: ?*Watcher = null,
    name_match: ?*callbacks.Match = null,
    item_match: ?*callbacks.Match = null,
    watcher_match: ?*callbacks.Match = null,
    pending: std.ArrayList(*Refresh) = .empty,
    host_name_buffer: [host_name_buffer_size]u8 = undefined,

    /// Joins the tray on `bus`: serves the watcher if its name is free, else
    /// follows the existing one. The caller keeps the bus and processes it.
    /// Free with `stop`.
    pub fn start(allocator: std.mem.Allocator, bus: Bus) !*Host {
        const host = try allocator.create(Host);
        host.* = .{ .allocator = allocator, .bus = bus, .state = TrayState.init(allocator) };
        errdefer host.stop();
        host.name_match = try callbacks.addMatch(allocator, bus, name_owner_rule, onNameOwnerChanged, host);
        host.item_match = try callbacks.addMatch(allocator, bus, item_signal_rule, onItemSignal, host);
        const host_name = try host.hostName();
        if (try bus.requestName(watcher_module.watcher_name) == .owned) {
            try host.serveWatcher(host_name);
        } else {
            try host.followWatcher(host_name);
        }
        return host;
    }

    /// Drops every match and item and frees the host. Close the bus right
    /// after: a reply that arrives later would refer to freed memory.
    pub fn stop(self: *Host) void {
        if (self.name_match) |match| match.remove();
        if (self.item_match) |match| match.remove();
        if (self.watcher_match) |match| match.remove();
        if (self.watcher) |watcher| {
            self.bus.releaseName(watcher_module.watcher_name) catch {}; // The bus may already be gone.
            watcher.destroy();
        }
        for (self.pending.items) |request| self.freeRefresh(request);
        self.pending.deinit(self.allocator);
        self.state.deinit();
        self.allocator.destroy(self);
    }

    // The name this host announces; requesting it is best effort because a
    // second host in one process (tests) would collide.
    fn hostName(self: *Host) ![:0]const u8 {
        const pid: u32 = @intCast(std.os.linux.getpid());
        const name = try std.fmt.bufPrintSentinel(&self.host_name_buffer, host_name_prefix ++ "{d}", .{pid}, 0);
        _ = try self.bus.requestName(name);
        return name;
    }

    fn serveWatcher(self: *Host, host_name: [:0]const u8) !void {
        self.watcher = try Watcher.create(self.allocator, self.bus, .{ .context = self, .on_item_registered = onOwnItemRegistered });
        try self.watcher.?.registerHost(host_name);
        log.info("tray: serving {s}", .{watcher_module.watcher_name});
    }

    fn followWatcher(self: *Host, host_name: [:0]const u8) !void {
        self.watcher_match = try callbacks.addMatch(self.allocator, self.bus, watcher_signal_rule, onWatcherSignal, self);
        try self.callWatcher("RegisterStatusNotifierHost", host_name, ignoreReply);
        try self.requestRegisteredItems();
        log.info("tray: following the existing {s}", .{watcher_module.watcher_name});
    }

    fn callWatcher(self: *Host, member: [:0]const u8, argument: [:0]const u8, handler: callbacks.MessageHandler) !void {
        const call = try self.bus.newMethodCall(watcher_module.watcher_name, watcher_module.watcher_path, watcher_module.watcher_interface, member);
        defer call.unref();
        try call.appendString(argument);
        try callbacks.callAsync(self.allocator, self.bus, call, handler, self);
    }

    fn requestRegisteredItems(self: *Host) !void {
        const call = try self.bus.newMethodCall(watcher_module.watcher_name, watcher_module.watcher_path, properties_interface, "Get");
        defer call.unref();
        try call.appendString(watcher_module.watcher_interface);
        try call.appendString("RegisteredStatusNotifierItems");
        try callbacks.callAsync(self.allocator, self.bus, call, onRegisteredItems, self);
    }

    // Starts tracking an item and reads its properties.
    fn addItem(self: *Host, service: []const u8, path: []const u8) !void {
        if (!try self.state.add(service, path)) return;
        errdefer _ = self.state.remove(service, path);
        try self.refresh(service, path);
    }

    // Sends GetAll to the item; `onProperties` stores the answer.
    fn refresh(self: *Host, service: []const u8, path: []const u8) !void {
        const request = try self.allocator.create(Refresh);
        errdefer self.allocator.destroy(request);
        const service_copy = try self.allocator.dupe(u8, service);
        errdefer self.allocator.free(service_copy);
        const path_copy = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(path_copy);
        request.* = .{ .host = self, .service = service_copy, .path = path_copy };
        try self.pending.append(self.allocator, request);
        errdefer _ = self.pending.pop();

        const service_name = try self.allocator.dupeSentinel(u8, service, 0);
        defer self.allocator.free(service_name);
        const object_path = try self.allocator.dupeSentinel(u8, path, 0);
        defer self.allocator.free(object_path);
        const call = try self.bus.newMethodCall(service_name, object_path, properties_interface, "GetAll");
        defer call.unref();
        try call.appendString(item_reader.item_interface);
        try callbacks.callAsync(self.allocator, self.bus, call, onProperties, request);
    }

    fn freeRefresh(self: *Host, request: *Refresh) void {
        self.allocator.free(request.service);
        self.allocator.free(request.path);
        self.allocator.destroy(request);
    }

    fn finishRefresh(self: *Host, request: *Refresh) void {
        for (self.pending.items, 0..) |candidate, index| {
            if (candidate != request) continue;
            _ = self.pending.swapRemove(index);
            break;
        }
        self.freeRefresh(request);
    }

    fn storeProperties(self: *Host, request: *const Refresh, reply: Message) !void {
        if (reply.errorName() != null) {
            // An item that cannot answer is not worth showing; one that
            // already showed keeps its last properties.
            const item = self.state.find(request.service, request.path) orelse return;
            if (!item.loaded) _ = self.state.remove(request.service, request.path);
            return;
        }
        const properties = try item_reader.readProperties(self.allocator, reply);
        _ = try self.state.applyProperties(request.service, request.path, reply.sender() orelse "", properties);
    }
};

fn hostFromContext(context: ?*anyopaque) *Host {
    return @ptrCast(@alignCast(context.?));
}

fn ignoreReply(_: ?*anyopaque, _: Message) void {}

fn onOwnItemRegistered(context: ?*anyopaque, address: item_address.ItemAddress) void {
    hostFromContext(context).addItem(address.service, address.path) catch |err| {
        log.warn("tray: cannot track item {s}: {s}", .{ address.service, @errorName(err) });
    };
}

fn onProperties(context: ?*anyopaque, reply: Message) void {
    const request: *Refresh = @ptrCast(@alignCast(context.?));
    const host = request.host;
    defer host.finishRefresh(request);
    host.storeProperties(request, reply) catch |err| {
        log.warn("tray: cannot read properties of {s}: {s}", .{ request.service, @errorName(err) });
    };
}

fn onNameOwnerChanged(context: ?*anyopaque, message: Message) void {
    const host = hostFromContext(context);
    const name = message.readString() catch return;
    _ = message.readString() catch return; // The old owner.
    const new_owner = message.readString() catch return;
    if (new_owner.len > 0) return;
    _ = host.state.removeService(name);
    const watcher = host.watcher orelse return;
    watcher.forgetService(name) catch |err| log.warn("tray: cannot announce removal: {s}", .{@errorName(err)});
}

fn onItemSignal(context: ?*anyopaque, message: Message) void {
    const host = hostFromContext(context);
    const member = message.member() orelse return;
    if (!isChangeSignal(member)) return;
    const item = host.state.findBySignal(message.sender() orelse return, message.path() orelse return) orelse return;
    host.refresh(item.service, item.path) catch |err| {
        log.warn("tray: cannot re-read {s}: {s}", .{ item.service, @errorName(err) });
    };
}

fn isChangeSignal(member: []const u8) bool {
    for (item_change_signals) |name| {
        if (std.mem.eql(u8, name, member)) return true;
    }
    return false;
}

fn onWatcherSignal(context: ?*anyopaque, message: Message) void {
    const host = hostFromContext(context);
    const member = message.member() orelse return;
    const text = message.readString() catch return;
    const address = item_address.parse(text, "") orelse return;
    if (std.mem.eql(u8, member, "StatusNotifierItemRegistered")) {
        host.addItem(address.service, address.path) catch |err| {
            log.warn("tray: cannot track item {s}: {s}", .{ address.service, @errorName(err) });
        };
    } else if (std.mem.eql(u8, member, "StatusNotifierItemUnregistered")) {
        _ = host.state.remove(address.service, address.path);
    }
}

// The reply to Properties.Get of RegisteredStatusNotifierItems.
fn onRegisteredItems(context: ?*anyopaque, reply: Message) void {
    const host = hostFromContext(context);
    if (reply.errorName() != null) return;
    readRegisteredItems(host, reply) catch |err| {
        log.warn("tray: cannot read the registered items: {s}", .{@errorName(err)});
    };
}

fn readRegisteredItems(host: *Host, reply: Message) !void {
    _ = try reply.enterContainer(.variant, "as");
    _ = try reply.enterContainer(.array, "s");
    while (try reply.nextArrayString()) |text| {
        const address = item_address.parse(text, "") orelse continue;
        try host.addItem(address.service, address.path);
    }
}

test {
    _ = @import("host_test.zig");
}
