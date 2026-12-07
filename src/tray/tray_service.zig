// SPDX-License-Identifier: GPL-3.0-or-later
//! The tray as the event loop sees it: one session bus connection, the
//! watcher/host on it, and the icons ready to draw. It exists only while the
//! bar shows the `tray` module, so the default config opens no bus at all.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const callbacks = @import("../dbus/callbacks.zig");
const Host = @import("host.zig").Host;
const item_reader = @import("item_reader.zig");
const icon_lookup = @import("icon_lookup.zig");
const tray_state = @import("tray_state.zig");
const tray_icons = @import("tray_icons.zig");
const Action = @import("item_action.zig").Action;

const log = std.log.scoped(.tray);

/// Side of a drawn tray icon, in pixels.
pub const icon_size = tray_state.wanted_icon_size;

/// Where icon themes live, from the environment.
pub const Environment = struct {
    /// `XDG_DATA_DIRS`; null means the usual default.
    data_dirs: ?[]const u8 = null,
    /// `HOME`, for `~/.local/share/icons`.
    home: ?[]const u8 = null,
};

/// The running tray. Lives on the heap because the host and the icon search
/// paths point into it. Make with `open`, free with `close`.
pub const Tray = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    environment: Environment,
    bus: Bus,
    host: *Host,
    /// The `[tray] icon_theme` in use; `paths` borrows its text.
    theme: schema.Name,
    paths: icon_lookup.SearchPaths,
    icons: tray_icons.IconCache,
    /// The state generation the icons were last built from.
    built_generation: ?u32 = null,

    /// Connects to the session bus and joins the tray there. Fails (after
    /// logging why) when there is no bus. Free with `close`.
    pub fn open(allocator: std.mem.Allocator, io: std.Io, environment: Environment, theme: schema.Name) !*Tray {
        const bus = Bus.openSession() catch |err| {
            log.warn("tray: no session bus ({s}), the tray stays empty", .{@errorName(err)});
            return err;
        };
        return start(allocator, io, environment, theme, bus) catch |err| {
            log.warn("tray: cannot join the tray on the session bus: {s}", .{@errorName(err)});
            return err;
        };
    }

    /// Joins the tray on `bus`, which the tray owns from now on (also when
    /// this fails). Free with `close`.
    pub fn start(allocator: std.mem.Allocator, io: std.Io, environment: Environment, theme: schema.Name, bus: Bus) !*Tray {
        errdefer bus.close();
        const self = try allocator.create(Tray);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .io = io,
            .environment = environment,
            .bus = bus,
            .host = undefined,
            .theme = theme,
            .paths = undefined,
            .icons = tray_icons.IconCache.init(allocator),
        };
        self.paths = try self.searchPaths();
        errdefer self.paths.deinit();
        self.host = try Host.start(allocator, bus);
        return self;
    }

    /// Leaves the bus and frees everything, including the entries the bars
    /// were given.
    pub fn close(self: *Tray) void {
        // The host goes before the bus: see `Host.stop`.
        self.host.stop();
        self.bus.close();
        self.icons.deinit();
        self.paths.deinit();
        self.allocator.destroy(self);
    }

    /// Uses `theme` for icons from now on; true when it changed, and then
    /// the entries are rebuilt.
    pub fn setTheme(self: *Tray, theme: schema.Name) !bool {
        if (std.mem.eql(u8, theme.slice(), self.theme.slice())) return false;
        const old_theme = self.theme;
        self.theme = theme;
        const paths = self.searchPaths() catch |err| {
            self.theme = old_theme;
            return err;
        };
        self.paths.deinit();
        self.paths = paths;
        self.icons.clear();
        self.built_generation = null;
        _ = try self.rebuildIcons();
        return true;
    }

    /// What to `poll` for on the bus right now.
    pub fn pollFd(self: *const Tray) !posix.pollfd {
        return .{ .fd = try self.bus.fd(), .events = try self.bus.events(), .revents = 0 };
    }

    /// How long `poll` may wait before the bus needs `process` again; -1
    /// when the bus has nothing pending, so an idle tray never wakes us.
    pub fn timeoutMs(self: *const Tray) !i32 {
        return try self.bus.timeoutMs() orelse -1;
    }

    /// Handles what arrived on the bus. Returns true when the entries
    /// changed and the bars must be shown them again. An error means the
    /// bus is gone.
    pub fn process(self: *Tray) !bool {
        try self.bus.process();
        return self.rebuildIcons();
    }

    /// The icons to draw, left to right. Valid until the next `process`,
    /// `setTheme` or `close`.
    pub fn entries(self: *const Tray) []const tray_icons.Entry {
        return self.icons.entries.items;
    }

    /// Sends `action` to the item drawn at `index`. Best effort: an item
    /// that is gone or refuses is not worth more than a debug line.
    pub fn send(self: *Tray, index: usize, action: Action) void {
        if (index >= self.icons.entries.items.len) return;
        const entry = self.icons.entries.items[index];
        self.sendTo(entry.service, entry.path, action) catch |err| {
            log.debug("tray: cannot send {s} to {s}: {s}", .{ action.member(), entry.service, @errorName(err) });
        };
    }

    fn sendTo(self: *Tray, service: []const u8, path: []const u8, action: Action) !void {
        const service_name = try self.allocator.dupeSentinel(u8, service, 0);
        defer self.allocator.free(service_name);
        const object_path = try self.allocator.dupeSentinel(u8, path, 0);
        defer self.allocator.free(object_path);
        const call = try self.bus.newMethodCall(service_name, object_path, item_reader.item_interface, action.member());
        defer call.unref();
        try action.appendArguments(call);
        try callbacks.callAsync(self.allocator, self.bus, call, logErrorReply, null);
    }

    // Rebuilds the entries when the state moved on; true when it did.
    fn rebuildIcons(self: *Tray) !bool {
        const state = &self.host.state;
        if (self.built_generation == state.generation) return false;
        const old_count = self.icons.entries.items.len;
        try self.icons.refresh(self.io, self.paths, state, icon_size);
        self.built_generation = state.generation;
        const count = self.icons.entries.items.len;
        if (count != old_count) log.info("tray: {d} item(s)", .{count});
        return true;
    }

    fn searchPaths(self: *const Tray) !icon_lookup.SearchPaths {
        return icon_lookup.SearchPaths.init(self.allocator, self.theme.slice(), self.environment.data_dirs, self.environment.home);
    }
};

// Items answer clicks with nothing or an error; only the error is of interest,
// and only when debugging an item.
fn logErrorReply(_: ?*anyopaque, reply: Message) void {
    const name = reply.errorName() orelse return;
    log.debug("tray: item answered {s}", .{name});
}

/// Opens or closes `tray` to match `config`: open while the bar shows the
/// tray module, closed otherwise. A tray that is kept takes the configured
/// icon theme. Returns true when the entries the bars should show changed.
pub fn sync(
    allocator: std.mem.Allocator,
    io: std.Io,
    tray: *?*Tray,
    environment: Environment,
    config: *const schema.Config,
) bool {
    const wanted = config.bar.shows(.tray);
    if (tray.*) |open_tray| {
        if (wanted) return open_tray.setTheme(config.tray.icon_theme) catch |err| {
            log.warn("tray: cannot switch icon theme: {s}", .{@errorName(err)});
            return false;
        };
        open_tray.close();
        tray.* = null;
        return true;
    }
    if (!wanted) return false;
    // `open` has logged why it failed; a reload tries again.
    tray.* = Tray.open(allocator, io, environment, config.tray.icon_theme) catch return false;
    return true;
}

test "the default config opens no tray" {
    var tray: ?*Tray = null;
    const config = schema.Config{};
    try std.testing.expect(!sync(std.testing.allocator, std.testing.io, &tray, .{}, &config));
    try std.testing.expect(tray == null);
}

test "a tray is opened on a private bus and shows no items yet" {
    const TestBus = @import("../dbus/test_bus.zig").TestBus;
    var test_bus: TestBus = undefined;
    try test_bus.start(std.testing.io);
    defer test_bus.stop(std.testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    const tray = try Tray.start(std.testing.allocator, std.testing.io, .{ .data_dirs = "/nonexistent" }, try schema.Name.of("hicolor"), bus);
    defer tray.close();
    _ = try tray.process();
    try std.testing.expectEqual(@as(usize, 0), tray.entries().len);
    try std.testing.expect(try tray.setTheme(try schema.Name.of("Adwaita")));
    try std.testing.expect(!try tray.setTheme(try schema.Name.of("Adwaita")));
    tray.send(0, .activate);
}
