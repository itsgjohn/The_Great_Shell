// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the dock into the loop: while `[dock] enabled` is on it follows the
//! compositor's window list, keeps the desktop-app index, the pinned ids and
//! the item icons, rebuilds the items whenever a window or pin changes, turns
//! pointer input into activations, launches, pins and closes, and runs the
//! one timer of the tooltip and auto-hide delays. Nothing is bound, indexed
//! or drawn while it is off.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const Connection = @import("../wayland/connection.zig").Connection;
const ForeignToplevels = @import("../wayland/foreign_toplevel.zig").ForeignToplevels;
const app_index = @import("../launcher/app_index.zig");
const launcher_module = @import("../launcher/launcher.zig");
const IconCache = @import("../launcher/app_icons.zig").IconCache;
const app_match = @import("../dock/app_match.zig");
const dock_model = @import("../dock/dock_model.zig");
const pin_store = @import("../dock/pin_store.zig");
const Behaviour = @import("../dock/dock_behaviour.zig").Behaviour;
const dock_painter = @import("../dock/dock_painter.zig");
const dock_clicks = @import("../dock/dock_clicks.zig");
const DeadlineTimer = @import("deadline_timer.zig").DeadlineTimer;
const poll_slot = @import("poll_slot.zig");
const nowMs = @import("../anim/monotonic.zig").nowMs;

/// The dock as a loop source (see `sources.zig`).
pub const DockSource = struct {
    /// Poll slots this source needs: the timer.
    pub const slot_count = 1;

    io: std.Io,
    allocator: std.mem.Allocator,
    environment: launcher_module.Environment,
    connection: ?*Connection = null,
    toplevels: ?*ForeignToplevels = null,
    apps: app_index.AppIndex,
    apps_loaded: bool = false,
    pins: pin_store.Pins,
    model: dock_model.DockModel,
    settings: schema.Dock = .{},
    /// The launcher's terminal, for apps that run in one.
    terminal: schema.Name = .{},
    icon_theme: schema.Name = .{},
    /// The item icons at the dock's size; open while the dock is on.
    icons: ?IconCache = null,
    /// What the painter shows of each item; names point into `model`.
    item_views: std.ArrayList(dock_painter.ItemView) = .empty,
    behaviour: Behaviour = .{},
    menu: dock_clicks.MenuTarget = .{},
    timer: ?DeadlineTimer = null,
    /// The item count last logged, so a rebuild that changes nothing is silent.
    logged_count: ?usize = null,

    /// A closed source; `sync` opens it when the config turns the dock on.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: launcher_module.Environment) DockSource {
        return .{
            .io = io,
            .allocator = allocator,
            .environment = environment,
            .apps = app_index.AppIndex.init(allocator),
            .pins = pin_store.Pins.init(allocator),
            .model = dock_model.DockModel.init(allocator),
        };
    }

    /// Gives the source the compositor connection, before the first `sync`.
    pub fn attach(self: *DockSource, connection: *Connection) void {
        self.connection = connection;
    }

    /// Follows `[dock]`: binds the window list when turned on, lets go of
    /// everything when turned off.
    pub fn sync(self: *DockSource, config: *const schema.Config) void {
        const icon_size_changed = self.settings.icon_size != config.dock.icon_size;
        self.settings = config.dock;
        self.terminal = config.launcher.terminal;
        self.icon_theme = config.tray.icon_theme;
        if (!config.dock.enabled) return self.release();
        self.loadPins();
        if (self.toplevels == null) self.bind();
        if (self.timer == null) self.openTimer();
        if (icon_size_changed) self.closeIcons();
        if (self.icons == null) self.openIcons();
        self.behaviour.reset(config.dock.auto_hide, nowMs());
        self.menu = .{};
        self.rebuild();
        self.arm();
    }

    /// Lets go of the window list and frees everything the dock holds.
    pub fn close(self: *DockSource) void {
        self.release();
        self.apps.deinit();
        self.pins.deinit();
        self.model.deinit();
        self.item_views.deinit(self.allocator);
    }

    /// Points the slot at the timer while the dock is on.
    pub fn setPollFds(self: *DockSource, slots: *[slot_count]posix.pollfd) i32 {
        slots[0].fd = if (self.timer) |timer| timer.fd else poll_slot.unused_fd;
        return poll_slot.wait_forever;
    }

    /// Shows a tooltip or hides the dock when a delay ran out.
    pub fn process(self: *DockSource, slots: *const [slot_count]posix.pollfd) bool {
        if (slots[0].revents == 0) return false;
        const timer = self.timer orelse return false;
        timer.drain();
        const was_hidden = self.behaviour.hidden;
        self.behaviour.timerFired(nowMs());
        if (!self.behaviour.menu_open) self.menu = .{};
        logHidden(was_hidden, self.behaviour.hidden);
        self.arm();
        return true;
    }

    /// Hands the dock to its surfaces, or takes it away while off.
    pub fn show(self: *const DockSource, bars: *BarSet) void {
        const view = self.currentView();
        const gone = bars.overlays.dock.show(bars.allocator, bars.connection, bars.font, view, bars.animation);
        for (gone.ids) |id| bars.pointer.releaseFrom(id);
    }

    /// Rebuilds the items when the compositor changed a window, and shows them.
    pub fn followCompositor(self: *DockSource, bars: *BarSet) void {
        const toplevels = self.toplevels orelse return;
        if (toplevels.finished) {
            std.log.warn("dock: the compositor ended the window list", .{});
            self.release();
            return self.show(bars);
        }
        if (!toplevels.takeChanged()) return;
        self.rebuild();
        self.show(bars);
    }

    /// Follows the pointer on the dock's surfaces. True when the dock must
    /// be shown again.
    pub fn handlePointer(self: *DockSource, input: dock_clicks.PointerInput) bool {
        if (!self.settings.enabled) return false;
        const was_hidden = self.behaviour.hidden;
        const context = dock_clicks.Context{
            .io = self.io,
            .allocator = self.allocator,
            .apps = &self.apps,
            .pins = &self.pins,
            .toplevels = self.toplevels,
            .terminal = self.terminal.slice(),
            .state_home = self.environment.state_home,
            .home = self.environment.apps.home,
        };
        const result = dock_clicks.handle(context, &self.behaviour, &self.menu, self.model.items, input, nowMs());
        if (result.pins_changed) self.rebuild();
        logHidden(was_hidden, self.behaviour.hidden);
        self.arm();
        return result.redraw;
    }

    fn currentView(self: *const DockSource) ?dock_painter.View {
        if (!self.settings.enabled) return null;
        const behaviour = &self.behaviour;
        return .{
            .edge = self.settings.edge,
            .icon_size = self.settings.icon_size,
            .reserve = self.settings.reserve,
            .auto_hide = self.settings.auto_hide,
            .items = self.item_views.items,
            .hovered = behaviour.hovered,
            .hidden = behaviour.hidden,
            .tooltip = behaviour.tooltip,
            .menu = self.menu.view(self.model.items, behaviour.menu_row),
        };
    }

    fn bind(self: *DockSource) void {
        const connection = self.connection orelse return;
        self.toplevels = ForeignToplevels.open(self.allocator, connection) catch |err| {
            std.log.warn("dock: cannot follow windows: {s}", .{@errorName(err)});
            return;
        };
    }

    fn openTimer(self: *DockSource) void {
        self.timer = DeadlineTimer.open() catch |err| {
            std.log.warn("dock: no timer, no tooltips or auto-hide: {s}", .{@errorName(err)});
            return;
        };
    }

    fn openIcons(self: *DockSource) void {
        const apps = self.environment.apps;
        self.icons = IconCache.init(self.allocator, self.io, self.icon_theme.slice(), apps.data_dirs, apps.home) catch |err| {
            std.log.warn("dock: no icon lookup: {s}", .{@errorName(err)});
            return;
        };
        self.icons.?.side = self.settings.icon_size;
    }

    fn closeIcons(self: *DockSource) void {
        if (self.icons) |*icons| icons.deinit();
        self.icons = null;
    }

    // Sets the timer to the behaviour's next deadline.
    fn arm(self: *DockSource) void {
        const timer = self.timer orelse return;
        timer.arm(self.behaviour.deadline()) catch |err| {
            std.log.warn("dock: cannot set the timer: {s}", .{@errorName(err)});
        };
    }

    fn release(self: *DockSource) void {
        if (self.toplevels) |toplevels| toplevels.close();
        self.toplevels = null;
        if (self.timer) |timer| timer.close();
        self.timer = null;
        self.closeIcons();
        if (self.apps_loaded) self.apps.deinit();
        self.apps = app_index.AppIndex.init(self.allocator);
        self.apps_loaded = false;
        self.logged_count = null;
        self.item_views.clearRetainingCapacity();
        self.model.deinit();
        self.model = dock_model.DockModel.init(self.allocator);
        self.behaviour = .{};
        self.menu = .{};
    }

    // The state file wins over the config list once it exists.
    fn loadPins(self: *DockSource) void {
        self.pins.deinit();
        self.pins = pin_store.Pins.init(self.allocator);
        if (self.loadStateFile()) return;
        for (self.settings.pinned.slice()) |name| {
            _ = self.pins.pin(name.slice()) catch return;
        }
    }

    // True when the state file existed and was used.
    fn loadStateFile(self: *DockSource) bool {
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = pin_store.filePath(&buffer, self.environment.state_home, self.environment.apps.home) orelse return false;
        const loaded = pin_store.load(self.io, self.allocator, path) catch |err| {
            std.log.warn("dock: cannot read {s}: {s}", .{ path, @errorName(err) });
            return false;
        };
        const pins = loaded orelse return false;
        self.pins.deinit();
        self.pins = pins;
        return true;
    }

    fn rebuild(self: *DockSource) void {
        self.refreshApps();
        self.rebuildModel() catch |err| {
            std.log.warn("dock: cannot update: {s}", .{@errorName(err)});
            return;
        };
        self.rebuildViews() catch |err| {
            std.log.warn("dock: cannot update: {s}", .{@errorName(err)});
            self.item_views.clearRetainingCapacity();
        };
        if (!self.menu.stillThere(self.model.items)) self.behaviour.closeMenu(nowMs());
        if (self.logged_count == self.model.items.len) return;
        self.logged_count = self.model.items.len;
        std.log.info("dock: {d} item(s)", .{self.model.items.len});
    }

    // Reads the desktop files on first use and again after an install.
    fn refreshApps(self: *DockSource) void {
        if (self.apps_loaded and !self.apps.isStale(self.io)) return;
        self.apps.load(self.io, self.environment.apps) catch |err| {
            std.log.warn("dock: cannot read desktop files: {s}", .{@errorName(err)});
            return;
        };
        self.apps_loaded = true;
    }

    fn rebuildModel(self: *DockSource) !void {
        var scratch = std.heap.ArenaAllocator.init(self.allocator);
        defer scratch.deinit();
        const arena = scratch.allocator();
        const catalog = try arena.alloc(dock_model.CatalogApp, self.apps.entries.len);
        for (self.apps.entries, catalog) |entry, *app| {
            app.* = .{ .id = app_match.stripDesktopSuffix(entry.id), .name = entry.name, .icon = entry.icon, .wm_class = entry.startup_wm_class };
        }
        const windows = try windowsOf(arena, self.toplevels);
        try self.model.rebuild(self.allocator, self.pins.slice(), catalog, windows);
    }

    fn rebuildViews(self: *DockSource) !void {
        self.item_views.clearRetainingCapacity();
        for (self.model.items) |item| {
            const pixels = if (self.icons) |*icons| icons.get(item.icon) else null;
            try self.item_views.append(self.allocator, .{ .name = item.name, .icon_pixels = pixels, .dots = item.indicatorCount(), .focused = item.focused });
        }
    }
};

fn logHidden(was_hidden: bool, hidden: bool) void {
    if (was_hidden == hidden) return;
    std.log.info("dock: {s}", .{if (hidden) "hidden" else "shown"});
}

// The open windows as the model wants them; none while the list is not bound.
fn windowsOf(arena: std.mem.Allocator, toplevels: ?*const ForeignToplevels) ![]const dock_model.Window {
    const list = toplevels orelse return &.{};
    const windows = try arena.alloc(dock_model.Window, list.count());
    for (windows, 0..) |*window, index| {
        const toplevel = list.at(index);
        window.* = .{ .id = toplevel.id, .app_id = toplevel.app_id, .last_active = toplevel.last_active, .activated = toplevel.activated };
    }
    return windows;
}

test "a disabled dock binds and indexes nothing" {
    var source = DockSource.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();
    source.sync(&schema.Config{});
    try std.testing.expect(source.toplevels == null);
    try std.testing.expect(!source.apps_loaded);
    try std.testing.expect(source.timer == null);
    try std.testing.expectEqual(@as(usize, 0), source.model.items.len);
    try std.testing.expect(source.currentView() == null);
}

test "the config pins show as items without a compositor" {
    var source = DockSource.init(std.testing.io, std.testing.allocator, .{ .apps = .{ .data_dirs = ".zig-cache/tmp/no-such-dock-data" } });
    defer source.close();
    var config = schema.Config{};
    config.dock.enabled = true;
    try config.dock.pinned.append(try schema.Name.of("foot"));
    source.sync(&config);
    try std.testing.expectEqual(@as(usize, 1), source.model.items.len);
    try std.testing.expectEqualStrings("foot", source.model.items[0].key);
    try std.testing.expectEqual(@as(usize, 1), source.currentView().?.items.len);
    config.dock.enabled = false;
    source.sync(&config);
    try std.testing.expectEqual(@as(usize, 0), source.model.items.len);
}
