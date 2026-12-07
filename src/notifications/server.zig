// SPDX-License-Identifier: GPL-3.0-or-later
//! The `org.freedesktop.Notifications` service on the session bus. It claims
//! the name only while it exists, turns `Notify` calls into entries of the
//! store, and sends `NotificationClosed` and `ActionInvoked` back. It draws
//! nothing: popups are the job of a surface that reads `store`.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const schema = @import("../config/schema.zig");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const Interface = @import("../dbus/interface.zig").Interface;
const ExportedObject = @import("../dbus/object.zig").ExportedObject;
const monotonic = @import("../anim/monotonic.zig");
const version = @import("../version.zig");
const notification_module = @import("notification.zig");
const store_module = @import("notification_store.zig");
const hints_module = @import("hints.zig");

const Store = store_module.Store;
const log = std.log.scoped(.notifications);

/// The well-known bus name, and the interface and object path it serves.
pub const service_name = "org.freedesktop.Notifications";
pub const object_path = "/org/freedesktop/Notifications";

const server_name = "ryoku-shell";
const server_vendor = "Ryoku";
/// The version of the notification specification followed.
const spec_version = "1.2";

/// Why a server could not start.
pub const StartError = error{NameTaken};

/// The store settings the config asks for. `dnd` is the starting state only.
pub fn settingsFrom(config: schema.Notifications) store_module.Settings {
    return .{
        .default_timeout_ms = config.timeout_ms,
        .max_popups = config.max_popups,
        .history_size = config.history_size,
        .dnd = config.dnd,
    };
}

/// The running service. Lives on the heap because the exported object points
/// at it. Make with `open` or `start`, free with `stop`.
pub const Server = struct {
    allocator: std.mem.Allocator,
    bus: Bus,
    object: *ExportedObject,
    store: Store,
    /// The `dnd` the config had last, so a reload that does not change it
    /// leaves a `dnd` set by command alone.
    config_dnd: bool,

    /// Connects to the session bus and serves there. Fails (after logging
    /// why) when there is no bus or the name is taken. Free with `stop`.
    pub fn open(allocator: std.mem.Allocator, config: schema.Notifications) !*Server {
        const bus = Bus.openSession() catch |err| {
            log.warn("notifications: no session bus ({s}), not serving", .{@errorName(err)});
            return err;
        };
        return start(allocator, bus, settingsFrom(config)) catch |err| {
            if (err == error.NameTaken) {
                log.warn("notifications: name taken, not serving", .{});
            } else {
                log.warn("notifications: cannot serve: {s}", .{@errorName(err)});
            }
            return err;
        };
    }

    /// Serves on `bus`, which the server owns from now on (also when this
    /// fails). Fails with `error.NameTaken` when another program serves
    /// notifications. Free with `stop`.
    pub fn start(allocator: std.mem.Allocator, bus: Bus, settings: store_module.Settings) !*Server {
        errdefer bus.close();
        const self = try allocator.create(Server);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .bus = bus,
            .object = undefined,
            .store = Store.init(allocator, settings),
            .config_dnd = settings.dnd,
        };
        errdefer self.store.deinit();
        self.object = try ExportedObject.create(allocator, bus, object_path, &interface_description, self);
        errdefer self.object.destroy();
        if (try bus.requestName(service_name) == .taken) return error.NameTaken;
        log.info("notifications: serving", .{});
        return self;
    }

    /// Leaves the bus (which gives up the name) and frees everything.
    pub fn stop(self: *Server) void {
        // The object goes before the bus: see `watcher.zig`.
        self.object.destroy();
        self.bus.close();
        self.store.deinit();
        self.allocator.destroy(self);
    }

    /// Uses the numbers of a reloaded config; Do Not Disturb follows the
    /// config only when the config's own value changed.
    pub fn applyConfig(self: *Server, config: schema.Notifications) void {
        const settings = settingsFrom(config);
        self.store.setLimits(settings.default_timeout_ms, settings.max_popups, settings.history_size) catch |err| {
            log.warn("notifications: cannot apply limits: {s}", .{@errorName(err)});
        };
        self.flushClosed();
        if (config.dnd == self.config_dnd) return;
        self.config_dnd = config.dnd;
        self.setDnd(config.dnd);
    }

    /// What to `poll` for on the bus right now.
    pub fn pollFd(self: *const Server) !posix.pollfd {
        return .{ .fd = try self.bus.fd(), .events = try self.bus.events(), .revents = 0 };
    }

    /// How long `poll` may wait before `process` is due again (the bus's own
    /// deadline or the next expiry); -1 when nothing is pending.
    pub fn timeoutMs(self: *const Server) !i32 {
        const bus_wait = try self.bus.timeoutMs();
        const expiry_wait = self.expiryWaitMs();
        if (bus_wait == null) return expiry_wait orelse -1;
        if (expiry_wait == null) return bus_wait.?;
        return @min(bus_wait.?, expiry_wait.?);
    }

    fn expiryWaitMs(self: *const Server) ?i32 {
        const deadline = self.store.nextDeadlineMs() orelse return null;
        const wait = @max(deadline - monotonic.nowMs(), 0);
        return @intCast(@min(wait, std.math.maxInt(i32)));
    }

    /// Handles the bus and the timers. True when the store changed. An
    /// error means the bus is gone.
    pub fn process(self: *Server) !bool {
        const before = self.store.generation;
        try self.bus.process();
        self.store.expireDue(monotonic.nowMs()) catch |err| {
            log.warn("notifications: cannot expire: {s}", .{@errorName(err)});
        };
        self.flushClosed();
        return self.store.generation != before;
    }

    /// Closes the notification `id` as the user dismissed it. True when it
    /// was open.
    pub fn dismiss(self: *Server, id: u32) bool {
        return self.closeWithReason(id, .dismissed);
    }

    /// The user chose action `key` of notification `id`: tells the sender,
    /// then closes it. False when there is no such open notification or
    /// action.
    pub fn invokeAction(self: *Server, id: u32, key: []const u8) bool {
        const entry = self.store.find(id) orelse return false;
        if (!entry.open) return false;
        if (!entry.notification.hasAction(key)) return false;
        self.emitActionInvoked(id, key);
        _ = self.dismiss(id);
        return true;
    }

    /// The user picked notification `id` in the history list: its `default`
    /// action is invoked when the sender still offers it, then it leaves the
    /// history. False when there is no such notification.
    pub fn pickFromHistory(self: *Server, id: u32) bool {
        _ = self.invokeAction(id, "default");
        const found = self.store.forget(id) catch |err| {
            log.warn("notifications: cannot forget {d}: {s}", .{ id, @errorName(err) });
            return false;
        };
        self.flushClosed();
        return found;
    }

    /// Adds a notification from the shell itself (no D-Bus sender), stamped
    /// with the current time, and returns its id. Its actions reach nobody
    /// on the bus; the caller acts on them.
    pub fn postInternal(self: *Server, notification: notification_module.Notification) !u32 {
        var stamped = notification;
        stamped.received_unix_s = wallClockSeconds();
        const id = try self.store.add(.{ .notification = stamped }, monotonic.nowMs());
        log.info("notifications: {d} from {s}", .{ id, stamped.app_name.slice() });
        self.flushClosed();
        return id;
    }

    /// Dismisses everything and empties the history.
    pub fn clear(self: *Server) void {
        self.store.clearAll() catch |err| {
            log.warn("notifications: cannot clear: {s}", .{@errorName(err)});
        };
        self.flushClosed();
    }

    /// Turns Do Not Disturb on or off and says so in the log.
    pub fn setDnd(self: *Server, on: bool) void {
        self.store.setDnd(on);
        log.info("notifications: dnd {s}", .{if (on) "on" else "off"});
    }

    /// Writes one line per history entry, newest first:
    /// `id<TAB>app<TAB>summary`.
    pub fn writeHistory(self: *const Server, writer: *std.Io.Writer) !void {
        for (self.store.entries.items) |entry| {
            if (!entry.in_history) continue;
            const notification = &entry.notification;
            try writer.print("{d}\t", .{notification.id});
            try writeOneLine(writer, notification.app_name.slice());
            try writer.writeByte('\t');
            try writeOneLine(writer, notification.summary.slice());
            try writer.writeByte('\n');
        }
    }

    fn closeWithReason(self: *Server, id: u32, reason: store_module.CloseReason) bool {
        const was_open = self.store.dismiss(id, reason) catch |err| blk: {
            log.warn("notifications: cannot close {d}: {s}", .{ id, @errorName(err) });
            break :blk false;
        };
        self.flushClosed();
        return was_open;
    }

    // Sends the signals for the closes the store queued. A signal that
    // cannot be sent is only logged: the sender then never hears of it.
    fn flushClosed(self: *Server) void {
        for (self.store.pendingClosed()) |closed| {
            log.info("notifications: closed {d} ({d})", .{ closed.id, @backingInt(closed.reason) });
            self.emitClosed(closed) catch |err| {
                log.warn("notifications: cannot send NotificationClosed: {s}", .{@errorName(err)});
            };
        }
        self.store.clearClosed();
    }

    fn emitClosed(self: *Server, closed: store_module.Closed) !void {
        const signal = try self.object.newSignal("NotificationClosed");
        defer signal.unref();
        try signal.appendUint32(closed.id);
        try signal.appendUint32(@backingInt(closed.reason));
        try self.bus.send(signal);
    }

    fn emitActionInvoked(self: *Server, id: u32, key: []const u8) void {
        log.info("notifications: action {d} {s}", .{ id, key });
        self.sendActionInvoked(id, key) catch |err| {
            log.warn("notifications: cannot send ActionInvoked: {s}", .{@errorName(err)});
        };
    }

    fn sendActionInvoked(self: *Server, id: u32, key: []const u8) !void {
        const key_text = try self.allocator.dupeSentinel(u8, key, 0);
        defer self.allocator.free(key_text);
        const signal = try self.object.newSignal("ActionInvoked");
        defer signal.unref();
        try signal.appendUint32(id);
        try signal.appendString(key_text);
        try self.bus.send(signal);
    }
};

// Replaces what would break a one-line-per-entry list with spaces.
fn writeOneLine(writer: *std.Io.Writer, text: []const u8) !void {
    for (text) |byte| {
        try writer.writeByte(if (byte == '\n' or byte == '\r' or byte == '\t') ' ' else byte);
    }
}

fn fromContext(context: ?*anyopaque) *Server {
    return @ptrCast(@alignCast(context.?));
}

fn handleNotify(context: ?*anyopaque, call: Message, reply: Message) anyerror!void {
    const self = fromContext(context);
    var notification = notification_module.Notification{};
    const app_name = try call.readString();
    const replaces_id = try call.readUint32();
    const app_icon = try call.readString();
    notification.app_name = notification_module.AppNameText.of(app_name);
    notification.icon = notification_module.IconText.of(app_icon);
    notification.summary = notification_module.SummaryText.of(try call.readString());
    notification.body = notification_module.BodyText.of(try call.readString());
    try readActions(call, &notification);

    var hints = hints_module.Hints{};
    defer hints.deinit(self.allocator);
    try hints_module.read(self.allocator, call, &hints);
    const expire_timeout_ms = try call.readInt32();

    if (notification.icon.len == 0) notification.icon = hints.image_path;
    notification.urgency = hints.urgency;
    notification.transient = hints.transient;
    notification.image = hints.image;
    // The notification owns the image now, also if adding fails.
    hints.image = null;
    notification.received_unix_s = wallClockSeconds();

    const id = try self.store.add(.{
        .notification = notification,
        .replaces_id = replaces_id,
        .expire_timeout_ms = expire_timeout_ms,
    }, monotonic.nowMs());
    log.info("notifications: {d} from {s}", .{ id, app_name });
    try reply.appendUint32(id);
    self.flushClosed();
}

// Reads the `as` of alternating action keys and labels.
fn readActions(call: Message, notification: *notification_module.Notification) !void {
    if (!try call.enterContainer(.array, "s")) return error.InvalidArgs;
    while (try call.nextArrayString()) |key| {
        const label = (try call.nextArrayString()) orelse break;
        notification.addAction(key, label);
    }
    try call.exitContainer();
}

fn wallClockSeconds() i64 {
    var now: linux.timespec = undefined;
    // Cannot fail for the realtime clock with a valid pointer.
    _ = linux.clock_gettime(.REALTIME, &now);
    return now.sec;
}

fn handleCloseNotification(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    const id = try call.readUint32();
    // Closing a notification that is already gone is not an error.
    _ = fromContext(context).closeWithReason(id, .closed_by_call);
}

fn handleGetCapabilities(_: ?*anyopaque, _: Message, reply: Message) anyerror!void {
    try reply.appendStringArray(&.{ "body", "actions", "persistence", "icon-static" });
}

fn handleGetServerInformation(_: ?*anyopaque, _: Message, reply: Message) anyerror!void {
    try reply.appendString(server_name);
    try reply.appendString(server_vendor);
    try reply.appendString(version.shell_version);
    try reply.appendString(spec_version);
}

const interface_description: Interface = .{
    .name = service_name,
    .methods = &.{
        .{ .name = "Notify", .in_signature = "susssasa{sv}i", .out_signature = "u", .handler = handleNotify },
        .{ .name = "CloseNotification", .in_signature = "u", .handler = handleCloseNotification },
        .{ .name = "GetCapabilities", .out_signature = "as", .handler = handleGetCapabilities },
        .{ .name = "GetServerInformation", .out_signature = "ssss", .handler = handleGetServerInformation },
    },
    .signals = &.{
        .{ .name = "NotificationClosed", .signature = "uu" },
        .{ .name = "ActionInvoked", .signature = "us" },
    },
};
