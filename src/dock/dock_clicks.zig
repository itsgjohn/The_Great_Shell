// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns pointer input on the dock into what it asks for. Hover and leave
//! go to the timing rules (`dock_behaviour.zig`). A left click activates a
//! running app's next window or launches a pinned one, a middle click
//! launches a new instance, a right click opens the menu; a menu row starts
//! a new window, pins, unpins or closes the app's windows.

const std = @import("std");
const app_index = @import("../launcher/app_index.zig");
const ForeignToplevels = @import("../wayland/foreign_toplevel.zig").ForeignToplevels;
const dock_input = @import("dock_input.zig");
const dock_menu = @import("dock_menu.zig");
const dock_model = @import("dock_model.zig");
const pin_store = @import("pin_store.zig");
const dock_actions = @import("dock_actions.zig");
const Behaviour = @import("dock_behaviour.zig").Behaviour;
const MenuView = @import("dock_painter.zig").MenuView;

pub const PointerInput = dock_input.PointerInput;
const Item = dock_model.Item;

/// Longest app key the menu remembers; longer ones get no menu.
const max_key_bytes = 256;

/// The app whose menu is open, by key, so it stays with the app when the
/// item list is rebuilt.
pub const MenuTarget = struct {
    key_bytes: [max_key_bytes]u8 = undefined,
    key_len: ?usize = null,

    /// Remembers `key`; false when it is too long.
    pub fn set(self: *MenuTarget, key: []const u8) bool {
        if (key.len > max_key_bytes) return false;
        @memcpy(self.key_bytes[0..key.len], key);
        self.key_len = key.len;
        return true;
    }

    /// The index of the app in `items`, or null.
    pub fn index(self: *const MenuTarget, items: []const Item) ?usize {
        const len = self.key_len orelse return null;
        for (items, 0..) |item, position| {
            if (std.mem.eql(u8, item.key, self.key_bytes[0..len])) return position;
        }
        return null;
    }

    /// False when a menu is open for an app no longer in `items`.
    pub fn stillThere(self: *const MenuTarget, items: []const Item) bool {
        if (self.key_len == null) return true;
        return self.index(items) != null;
    }

    /// The menu to draw, with `row` hovered; null when none is open.
    pub fn view(self: *const MenuTarget, items: []const Item, row: ?usize) ?MenuView {
        const position = self.index(items) orelse return null;
        const item = items[position];
        return .{ .item = position, .entries = dock_menu.entriesFor(item.pinned, item.isRunning()), .row = row };
    }
};

/// What the clicks need from the dock source. All borrowed.
pub const Context = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    apps: *const app_index.AppIndex,
    pins: *pin_store.Pins,
    toplevels: ?*ForeignToplevels,
    terminal: []const u8,
    state_home: ?[]const u8,
    home: ?[]const u8,
};

/// What one input changed.
pub const Result = struct {
    /// Something drawn changed.
    redraw: bool = false,
    /// The pins changed, so the items must be rebuilt.
    pins_changed: bool = false,
};

/// Handles `input` at `now_ms` on the dock showing `items`.
pub fn handle(context: Context, behaviour: *Behaviour, menu: *MenuTarget, items: []const Item, input: PointerInput, now_ms: i64) Result {
    const before = Visible.of(behaviour);
    var result = Result{};
    switch (input) {
        .hover => |hit| switch (hit) {
            .item => |position| behaviour.hoverDock(position, now_ms),
            .plate => behaviour.hoverDock(null, now_ms),
            .menu_row => |row| behaviour.hoverMenu(row),
            .menu => behaviour.hoverMenu(null),
            .trigger => behaviour.hoverTrigger(now_ms),
        },
        .leave => |place| behaviour.leave(place, now_ms),
        .press => |press| result = pressed(context, behaviour, menu, items, press.hit, press.button, now_ms),
    }
    if (!behaviour.menu_open) menu.* = .{};
    result.redraw = result.redraw or !std.meta.eql(before, Visible.of(behaviour));
    return result;
}

// The parts of the behaviour that change what is drawn.
const Visible = struct {
    hovered: ?usize,
    tooltip: ?usize,
    menu_row: ?usize,
    menu_open: bool,
    hidden: bool,

    fn of(behaviour: *const Behaviour) Visible {
        return .{ .hovered = behaviour.hovered, .tooltip = behaviour.tooltip, .menu_row = behaviour.menu_row, .menu_open = behaviour.menu_open, .hidden = behaviour.hidden };
    }
};

fn pressed(context: Context, behaviour: *Behaviour, menu: *MenuTarget, items: []const Item, hit: dock_input.Hit, button: dock_input.Button, now_ms: i64) Result {
    switch (hit) {
        .item => |position| {
            if (position >= items.len) return .{};
            return pressItem(context, behaviour, menu, items[position], button, now_ms);
        },
        .plate => behaviour.closeMenu(now_ms),
        .menu_row => |row| {
            if (button != .left) return .{};
            const position = menu.index(items) orelse return .{};
            const item = items[position];
            const entries = dock_menu.entriesFor(item.pinned, item.isRunning());
            if (row >= entries.len) return .{};
            behaviour.closeMenu(now_ms);
            return .{ .redraw = true, .pins_changed = runEntry(context, item, entries.slice()[row]) };
        },
        .menu, .trigger => {},
    }
    return .{};
}

fn pressItem(context: Context, behaviour: *Behaviour, menu: *MenuTarget, item: Item, button: dock_input.Button, now_ms: i64) Result {
    switch (button) {
        .left => {
            behaviour.closeMenu(now_ms);
            const window = item.clickTarget() orelse {
                launch(context, item.key);
                return .{};
            };
            std.log.info("dock: activate {s}", .{item.key});
            if (context.toplevels) |toplevels| toplevels.activate(window);
        },
        .middle => {
            behaviour.closeMenu(now_ms);
            launch(context, item.key);
        },
        .right => {
            if (!menu.set(item.key)) return .{};
            behaviour.openMenu();
        },
    }
    return .{ .redraw = true };
}

// True when the pins changed.
fn runEntry(context: Context, item: Item, entry: dock_menu.Entry) bool {
    switch (entry) {
        .new_window => launch(context, item.key),
        .pin => return changePin(context, item.key, true),
        .unpin => return changePin(context, item.key, false),
        .close => {
            std.log.info("dock: close {s}", .{item.key});
            const toplevels = context.toplevels orelse return false;
            for (item.windows) |window| toplevels.closeWindow(window.id);
        },
    }
    return false;
}

fn changePin(context: Context, key: []const u8, pin: bool) bool {
    const changed = if (pin) context.pins.pin(key) catch |err| blk: {
        std.log.warn("dock: cannot pin {s}: {s}", .{ key, @errorName(err) });
        break :blk false;
    } else context.pins.unpin(key);
    if (!changed) return false;
    std.log.info("dock: {s} {s}", .{ if (pin) "pin" else "unpin", key });
    dock_actions.savePins(context.io, context.allocator, context.pins, context.state_home, context.home);
    return true;
}

fn launch(context: Context, key: []const u8) void {
    dock_actions.launch(context.allocator, context.apps, key, context.terminal, context.home);
}

const testing = std.testing;

test "the menu stays with its app by key" {
    var target = MenuTarget{};
    const items = [_]Item{
        .{ .key = "a", .name = "A", .icon = "", .pinned = true, .windows = &.{}, .focused = false },
        .{ .key = "b", .name = "B", .icon = "", .pinned = false, .windows = &.{.{ .id = 1 }}, .focused = false },
    };
    try testing.expect(target.stillThere(&items));
    try testing.expect(target.set("b"));
    try testing.expectEqual(@as(?usize, 1), target.index(&items));
    const shown = target.view(&items, 2).?;
    try testing.expectEqualSlices(dock_menu.Entry, &.{ .new_window, .pin, .close }, shown.entries.slice());
    try testing.expect(!target.stillThere(items[0..1]));
}

test "hovering an item asks for a redraw once" {
    var pins = pin_store.Pins.init(testing.allocator);
    defer pins.deinit();
    var apps = app_index.AppIndex.init(testing.allocator);
    defer apps.deinit();
    const context = Context{ .io = testing.io, .allocator = testing.allocator, .apps = &apps, .pins = &pins, .toplevels = null, .terminal = "foot", .state_home = null, .home = null };
    var behaviour = Behaviour{};
    var menu = MenuTarget{};
    try testing.expect(handle(context, &behaviour, &menu, &.{}, .{ .hover = .{ .item = 0 } }, 0).redraw);
    try testing.expect(!handle(context, &behaviour, &menu, &.{}, .{ .hover = .{ .item = 0 } }, 5).redraw);
}

test "a right click opens the menu and Unpin drops the pin" {
    // With no state folder the save warns on purpose.
    const saved_log_level = testing.log_level;
    testing.log_level = .err;
    defer testing.log_level = saved_log_level;
    var pins = pin_store.Pins.init(testing.allocator);
    defer pins.deinit();
    _ = try pins.pin("a");
    var apps = app_index.AppIndex.init(testing.allocator);
    defer apps.deinit();
    const context = Context{ .io = testing.io, .allocator = testing.allocator, .apps = &apps, .pins = &pins, .toplevels = null, .terminal = "foot", .state_home = null, .home = null };
    const items = [_]Item{.{ .key = "a", .name = "A", .icon = "", .pinned = true, .windows = &.{}, .focused = false }};
    var behaviour = Behaviour{};
    var menu = MenuTarget{};
    _ = handle(context, &behaviour, &menu, &items, .{ .press = .{ .hit = .{ .item = 0 }, .button = .right } }, 0);
    try testing.expect(behaviour.menu_open);
    const result = handle(context, &behaviour, &menu, &items, .{ .press = .{ .hit = .{ .menu_row = 1 }, .button = .left } }, 10);
    try testing.expect(result.pins_changed and !behaviour.menu_open);
    try testing.expectEqual(@as(usize, 0), pins.slice().len);
}
