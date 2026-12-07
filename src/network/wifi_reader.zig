// SPDX-License-Identifier: GPL-3.0-or-later
//! Follows NetworkManager's wifi for the network popout: whether the radio is
//! on (`WirelessEnabled`), the access points the wifi device sees, and which
//! of them have a saved connection. Also carries out the popout's two
//! requests: switch the radio, and join a saved network. Runs only while a
//! bar shows the network with popouts on. Reads once, then re-reads the list
//! when the device announces `AccessPointAdded`, `AccessPointRemoved` or a
//! new active access point.

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const callbacks = @import("../dbus/callbacks.zig");
const properties = @import("../dbus/properties.zig");
const wifi_state = @import("wifi_state.zig");
const PathBuffer = @import("path_buffer.zig").PathBuffer;

const Details = wifi_state.Details;
const Candidate = wifi_state.Candidate;
const log = std.log.scoped(.network);

const service = "org.freedesktop.NetworkManager";
const manager_path = "/org/freedesktop/NetworkManager";
const manager_interface = "org.freedesktop.NetworkManager";
const wireless_interface = "org.freedesktop.NetworkManager.Device.Wireless";
const access_point_interface = "org.freedesktop.NetworkManager.AccessPoint";
const settings_path = "/org/freedesktop/NetworkManager/Settings";
const settings_interface = "org.freedesktop.NetworkManager.Settings";
const saved_interface = "org.freedesktop.NetworkManager.Settings.Connection";
const properties_interface = "org.freedesktop.DBus.Properties";
/// The settings group of a saved wifi connection, which holds its SSID.
const wireless_settings = "802-11-wireless";
/// `NM80211ApFlags` bit for an access point that needs a password.
const privacy_flag: u32 = 1;
/// How many saved wifi connections are remembered.
const saved_capacity = 32;

// Signals of the wifi device; the rule is built with the device's path.
const signals_rule_format = "type='signal',sender='org.freedesktop.NetworkManager',path='{s}'," ++
    "interface='org.freedesktop.NetworkManager.Device.Wireless'";

/// A saved wifi connection: its SSID and where to find it.
const Saved = struct {
    ssid_bytes: [wifi_state.ssid_capacity]u8 = @splat(0),
    ssid_len: usize = 0,
    path: PathBuffer = .{},

    fn ssid(self: *const Saved) []const u8 {
        return self.ssid_bytes[0..self.ssid_len];
    }
};

/// The wifi state, kept up to date from the bus. On the heap because the bus
/// calls back into it; make with `start`, free with `stop`.
pub const WifiReader = struct {
    allocator: std.mem.Allocator,
    bus: Bus,
    listener: properties.Listener,
    manager_match: *callbacks.Match,
    /// Follow the wifi device; null while there is none.
    device_match: ?*callbacks.Match = null,
    signals_match: ?*callbacks.Match = null,
    device: PathBuffer = .{},
    active_access_point: PathBuffer = .{},
    enabled: bool = false,
    /// Set by the bus callbacks, which must not call; `takeChanged` re-reads.
    stale: bool = false,
    saved: [saved_capacity]Saved = @splat(.{}),
    saved_count: usize = 0,
    /// Where `onProperty` puts what it learns about one access point.
    building: ?*Candidate = null,
    /// Where `onProperty` puts the SSID of the saved connection being read.
    reading_saved: ?*Saved = null,
    scratch: [wifi_state.candidate_capacity]Candidate = @splat(.{}),
    /// The listed access points with their objects, for `activate`.
    chosen: [wifi_state.listed_count]Candidate = @splat(.{}),
    /// What the card shows.
    details: Details = .{},
    /// False until the first state was logged.
    published: bool = false,
    changed: bool = false,

    /// Reads the wifi on `bus` and follows it. Without NetworkManager or a
    /// wifi device the details stay unavailable. The bus stays the caller's;
    /// stop the reader before closing it.
    pub fn start(allocator: std.mem.Allocator, bus: Bus) !*WifiReader {
        const self = try allocator.create(WifiReader);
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
            log.info("network: wifi details unavailable ({s})", .{@errorName(err)});
            return self;
        };
        self.findDevice();
        self.followDevice();
        _ = self.takeChanged();
        return self;
    }

    /// Stops following the bus and frees the reader.
    pub fn stop(self: *WifiReader) void {
        self.dropDevice();
        self.manager_match.remove();
        self.allocator.destroy(self);
    }

    /// Returns whether the details changed since the last call, re-reading
    /// the access points first when the device said they moved.
    pub fn takeChanged(self: *WifiReader) bool {
        if (self.stale) self.refresh();
        defer self.changed = false;
        return self.changed;
    }

    /// Switches the radio on or off. NetworkManager answers with a property
    /// change, which updates the details.
    pub fn setEnabled(self: *WifiReader, on: bool) void {
        log.info("network: set wifi {s}", .{if (on) "on" else "off"});
        self.callManager("Set", .{ .set_wireless = on }) catch |err| {
            log.warn("network: cannot set wifi: {s}", .{@errorName(err)});
        };
    }

    /// Joins listed access point number `index` through its saved connection.
    /// One without a saved connection is only logged: there is no password
    /// entry.
    pub fn activate(self: *WifiReader, index: usize) void {
        if (index >= self.details.count) return;
        const candidate = &self.chosen[index];
        const name = candidate.access_point.ssid();
        if (!candidate.connection.isObject()) {
            log.info("network: {s} has no saved connection", .{name});
            return;
        }
        log.info("network: activate {s}", .{name});
        self.callManager("ActivateConnection", .{ .activate = candidate }) catch |err| {
            log.warn("network: cannot activate {s}: {s}", .{ name, @errorName(err) });
        };
    }

    const Request = union(enum) {
        set_wireless: bool,
        activate: *const Candidate,
    };

    // Sends a manager call without waiting; `onReply` logs a refusal.
    fn callManager(self: *WifiReader, member: [:0]const u8, request: Request) !void {
        const interface = if (request == .set_wireless) properties_interface else manager_interface;
        const call = try self.bus.newMethodCall(service, manager_path, interface, member);
        defer call.unref();
        switch (request) {
            .set_wireless => |on| {
                try call.appendString(manager_interface);
                try call.appendString("WirelessEnabled");
                try call.openContainer(.variant, "b");
                try call.appendBool(on);
                try call.closeContainer();
            },
            .activate => |candidate| {
                try call.appendObjectPath(candidate.connection.slice());
                try call.appendObjectPath(self.device.slice());
                try call.appendObjectPath(candidate.path.slice());
            },
        }
        // The reply handler needs no state, so a reply after `stop` is safe.
        try callbacks.callAsync(self.allocator, self.bus, call, onReply, null);
    }

    fn onReply(_: ?*anyopaque, reply: Message) void {
        const name = reply.errorName() orelse return;
        log.warn("network: request refused: {s}", .{name});
    }

    // ---- finding and following the device ----

    // The first device that has the wireless interface is the wifi device;
    // asking an ethernet device for it fails, which skips that device.
    fn findDevice(self: *WifiReader) void {
        self.device.clear();
        const request = self.bus.newMethodCall(service, manager_path, manager_interface, "GetDevices") catch return;
        defer request.unref();
        const reply = self.bus.call(request) catch return;
        defer reply.unref();
        if (!(reply.enterContainer(.array, "o") catch return)) return;
        while (reply.nextArrayObjectPath() catch return) |path| {
            if (!self.hasWireless(path)) continue;
            self.device.set(path);
            return;
        }
    }

    fn hasWireless(self: *WifiReader, path: [:0]const u8) bool {
        properties.readAll(self.bus, service, path, wireless_interface, &self.listener) catch return false;
        return true;
    }

    fn followDevice(self: *WifiReader) void {
        if (!self.device.isObject()) return;
        const path = self.device.slice();
        self.device_match = properties.watch(self.allocator, self.bus, service, path, wireless_interface, &self.listener) catch |err| {
            log.warn("network: cannot follow the wifi device: {s}", .{@errorName(err)});
            return;
        };
        var rule_buffer: [path_rule_capacity]u8 = undefined;
        const rule = std.fmt.bufPrintSentinel(&rule_buffer, signals_rule_format, .{path}, 0) catch return;
        self.signals_match = callbacks.addMatch(self.allocator, self.bus, rule, onAccessPointsChanged, self) catch |err| {
            log.warn("network: cannot follow access points: {s}", .{@errorName(err)});
            return;
        };
        self.stale = true;
    }

    fn dropDevice(self: *WifiReader) void {
        if (self.device_match) |match| match.remove();
        if (self.signals_match) |match| match.remove();
        self.device_match = null;
        self.signals_match = null;
    }

    // ---- reading the access points ----

    fn refresh(self: *WifiReader) void {
        // A change of `WirelessEnabled` can arrive on a machine without wifi.
        if (!self.device.isObject()) {
            self.stale = false;
            return;
        }
        self.readSaved();
        // The read below also finds the active access point.
        _ = self.hasWireless(self.device.slice());
        self.stale = false;
        var next = Details{ .available = self.device.isObject(), .enabled = self.enabled };
        if (next.available and self.enabled) {
            const found = self.collect();
            const count = wifi_state.choose(self.scratch[0..found], &self.chosen);
            for (self.chosen[0..count], 0..) |candidate, index| next.access_points[index] = candidate.access_point;
            next.count = @intCast(count);
        }
        self.publish(next);
    }

    fn publish(self: *WifiReader, next: Details) void {
        if (self.published and std.meta.eql(next, self.details)) return;
        const announce = !self.published or next.enabled != self.details.enabled or next.count != self.details.count;
        self.published = true;
        self.details = next;
        self.changed = true;
        if (!announce) return;
        log.info("network: wifi {s}, {d} access points", .{ if (next.enabled) "on" else "off", next.count });
    }

    // Reads every access point into `scratch` and returns how many.
    fn collect(self: *WifiReader) usize {
        const request = self.bus.newMethodCall(service, self.device.slice(), wireless_interface, "GetAccessPoints") catch return 0;
        defer request.unref();
        const reply = self.bus.call(request) catch return 0;
        defer reply.unref();
        if (!(reply.enterContainer(.array, "o") catch return 0)) return 0;
        var count: usize = 0;
        while (count < self.scratch.len) {
            const path = (reply.nextArrayObjectPath() catch break) orelse break;
            if (self.readAccessPoint(&self.scratch[count], path)) count += 1;
        }
        return count;
    }

    fn readAccessPoint(self: *WifiReader, candidate: *Candidate, path: [:0]const u8) bool {
        candidate.* = .{};
        candidate.path.set(path);
        self.building = candidate;
        defer self.building = null;
        properties.readAll(self.bus, service, path, access_point_interface, &self.listener) catch return false;
        const ap = &candidate.access_point;
        ap.active = self.active_access_point.equals(path);
        const saved = self.findSaved(ap.ssid()) orelse return true;
        ap.saved = true;
        candidate.connection = saved.path;
        return true;
    }

    fn findSaved(self: *const WifiReader, ssid: []const u8) ?*const Saved {
        for (self.saved[0..self.saved_count]) |*saved| {
            if (std.mem.eql(u8, saved.ssid(), ssid)) return saved;
        }
        return null;
    }

    // ---- reading the saved connections ----

    fn readSaved(self: *WifiReader) void {
        self.saved_count = 0;
        const request = self.bus.newMethodCall(service, settings_path, settings_interface, "ListConnections") catch return;
        defer request.unref();
        const reply = self.bus.call(request) catch return;
        defer reply.unref();
        if (!(reply.enterContainer(.array, "o") catch return)) return;
        while (self.saved_count < saved_capacity) {
            const path = (reply.nextArrayObjectPath() catch return) orelse return;
            const saved = &self.saved[self.saved_count];
            saved.* = .{};
            saved.path.set(path);
            if (self.readSavedSsid(saved)) self.saved_count += 1;
        }
    }

    // True when the connection at `saved.path` is a wifi one; its SSID is
    // then stored in `saved`.
    fn readSavedSsid(self: *WifiReader, saved: *Saved) bool {
        const request = self.bus.newMethodCall(service, saved.path.slice(), saved_interface, "GetSettings") catch return false;
        defer request.unref();
        const reply = self.bus.call(request) catch return false;
        defer reply.unref();
        self.reading_saved = saved;
        defer self.reading_saved = null;
        return self.findWirelessSettings(reply) catch false;
    }

    fn findWirelessSettings(self: *WifiReader, reply: Message) !bool {
        if (!try reply.enterContainer(.array, "{sa{sv}}")) return false;
        while (try reply.enterContainer(.dict_entry, "sa{sv}")) {
            const group = try reply.readString();
            if (std.mem.eql(u8, group, wireless_settings)) {
                try properties.deliver(reply, &self.listener);
                return true;
            }
            try reply.exitContainer();
        }
        return false;
    }

    // ---- bus callbacks ----

    // Property names of the manager, the device, an access point and a saved
    // connection are all different, so one listener serves them.
    fn onProperty(context: ?*anyopaque, name: []const u8, value: Message) void {
        const self: *WifiReader = @ptrCast(@alignCast(context.?));
        if (std.mem.eql(u8, name, "WirelessEnabled")) self.takeEnabled(value.readBool() catch return);
        if (std.mem.eql(u8, name, "ActiveAccessPoint")) self.takeActive(value.readObjectPath() catch return);
        if (std.mem.eql(u8, name, "ssid")) self.takeSavedSsid(value.readBytes() catch return);
        const candidate = self.building orelse return;
        const access_point = &candidate.access_point;
        // A value of an unexpected type is skipped: the service is not ours.
        if (std.mem.eql(u8, name, "Ssid")) access_point.setSsid(value.readBytes() catch return);
        if (std.mem.eql(u8, name, "Strength")) access_point.strength = value.readByte() catch return;
        if (std.mem.eql(u8, name, "Flags")) access_point.secured = access_point.secured or ((value.readUint32() catch return) & privacy_flag != 0);
        if (std.mem.eql(u8, name, "WpaFlags") or std.mem.eql(u8, name, "RsnFlags")) {
            access_point.secured = access_point.secured or ((value.readUint32() catch return) != 0);
        }
    }

    fn takeEnabled(self: *WifiReader, on: bool) void {
        if (on == self.enabled) return;
        self.enabled = on;
        self.stale = true;
    }

    fn takeActive(self: *WifiReader, path: []const u8) void {
        if (self.active_access_point.equals(path)) return;
        self.active_access_point.set(path);
        self.stale = true;
    }

    fn takeSavedSsid(self: *WifiReader, bytes: []const u8) void {
        const saved = self.reading_saved orelse return;
        const len = @min(bytes.len, saved.ssid_bytes.len);
        @memcpy(saved.ssid_bytes[0..len], bytes[0..len]);
        saved.ssid_len = len;
    }

    fn onDone(_: ?*anyopaque) void {
        // Nothing per group: `takeChanged` looks at the result once the bus
        // has finished processing.
    }

    fn onAccessPointsChanged(context: ?*anyopaque, _: Message) void {
        const self: *WifiReader = @ptrCast(@alignCast(context.?));
        self.stale = true;
    }
};

/// Room for the signal match rule with the longest device path.
const path_rule_capacity = 320;
