// SPDX-License-Identifier: GPL-3.0-or-later
//! The power menu's behaviour: opening and closing on the `power` commands,
//! turning keys and clicks into a new selection, a confirm step, an action
//! to run or a close, and saying what the panel shows. It does no I/O: the
//! action is handed back to the caller, which runs it. While `[power]
//! enabled` is false it never opens.

const std = @import("std");
const schema = @import("../config/schema.zig");
const power_layout = @import("power_layout.zig");
const power_painter = @import("power_painter.zig");
const power_state = @import("power_state.zig");

const Action = power_state.Action;
pub const View = power_painter.View;

/// What a `power` command did.
pub const CommandResult = enum { done, disabled };

/// The three `power` commands.
pub const Verb = enum { toggle, show, hide };

/// What the pointer did on the menu's surface.
pub const PointerInput = union(enum) {
    hover: power_layout.Hit,
    press: power_layout.Hit,
};

/// What a key or click led to, for the caller.
pub const Outcome = struct {
    /// The panel must be shown the menu again.
    changed: bool = false,
    /// An action to run now; the menu has closed.
    run: ?Action = null,
};

/// The power menu. Stays at one address once used.
pub const PowerMenu = struct {
    settings: schema.Power = .{},
    state: power_state.State = .{},
    is_open: bool = false,

    /// Takes the `[power]` settings; turning the menu off closes it.
    pub fn sync(self: *PowerMenu, config: *const schema.Config) void {
        self.settings = config.power;
        if (!self.settings.enabled) self.hide();
        if (self.is_open) self.state.ask_first = self.settings.confirm;
    }

    /// True when `verb` would open the menu now, so the caller can look up
    /// what the system allows before calling `command`.
    pub fn wouldOpen(self: *const PowerMenu, verb: Verb) bool {
        if (!self.settings.enabled or self.is_open) return false;
        return verb != .hide;
    }

    /// Runs one `power` command. `availability` is what the system allows,
    /// used when the command opens the menu. Nothing happens while disabled.
    pub fn command(self: *PowerMenu, verb: Verb, availability: power_state.Availability) CommandResult {
        if (!self.settings.enabled) return .disabled;
        switch (verb) {
            .show => self.open(availability),
            .hide => self.hide(),
            .toggle => if (self.is_open) self.hide() else self.open(availability),
        }
        return .done;
    }

    /// What the panel shows, or null while closed.
    pub fn view(self: *const PowerMenu) ?View {
        if (!self.is_open) return null;
        return .{
            .mode = self.state.mode,
            .selected = self.state.selected,
            .pending = self.state.pending,
            .availability = self.state.availability,
        };
    }

    /// Handles one key press or repeat.
    pub fn handleKey(self: *PowerMenu, symbol: u32) Outcome {
        if (!self.is_open) return .{};
        return self.apply(self.state.handleKey(symbol));
    }

    /// Hovering a button selects it; clicking one runs it; clicking the
    /// backdrop closes.
    pub fn handlePointer(self: *PowerMenu, input: PointerInput) Outcome {
        if (!self.is_open) return .{};
        switch (input) {
            .hover => |hit| switch (hit) {
                .button => |index| return .{ .changed = self.state.select(index) },
                .outside, .panel => return .{},
            },
            .press => |hit| switch (hit) {
                .button => |index| {
                    _ = self.state.select(index);
                    return self.apply(self.state.activate());
                },
                .outside => return self.apply(.close),
                .panel => return .{},
            },
        }
    }

    /// The compositor closed the surface, so the menu is closed as well.
    pub fn surfaceGone(self: *PowerMenu) void {
        self.hide();
    }

    fn open(self: *PowerMenu, availability: power_state.Availability) void {
        if (self.is_open) return;
        self.state.reset(availability, self.settings.confirm);
        self.is_open = true;
        std.log.info("power: open", .{});
    }

    fn hide(self: *PowerMenu) void {
        if (!self.is_open) return;
        self.is_open = false;
        std.log.info("power: closed", .{});
    }

    fn apply(self: *PowerMenu, effect: power_state.Effect) Outcome {
        switch (effect) {
            .none => return .{},
            .redraw => return .{ .changed = true },
            .ask => |action| {
                std.log.info("power: confirm {s}", .{action.logName()});
                return .{ .changed = true };
            },
            .run => |action| {
                self.hide();
                std.log.info("power: {s}", .{action.logName()});
                return .{ .changed = true, .run = action };
            },
            .close => {
                self.hide();
                return .{ .changed = true };
            },
        }
    }
};

const testing = std.testing;

fn enabledMenu(confirm: bool) PowerMenu {
    var menu = PowerMenu{};
    var config = schema.Config{};
    config.power.enabled = true;
    config.power.confirm = confirm;
    menu.sync(&config);
    return menu;
}

test "a disabled menu refuses every command and shows nothing" {
    var menu = PowerMenu{};
    menu.sync(&schema.Config{});
    try testing.expectEqual(CommandResult.disabled, menu.command(.show, .{}));
    try testing.expect(menu.view() == null);
    try testing.expect(!menu.wouldOpen(.show));
}

test "toggle opens and closes, and keys only matter while open" {
    var menu = enabledMenu(true);
    try testing.expect(!menu.handleKey(power_state.symbols.right).changed);
    try testing.expect(menu.wouldOpen(.toggle));
    try testing.expectEqual(CommandResult.done, menu.command(.toggle, .{}));
    try testing.expect(menu.view() != null);
    try testing.expect(!menu.wouldOpen(.show));
    try testing.expectEqual(CommandResult.done, menu.command(.toggle, .{}));
    try testing.expect(menu.view() == null);
}

test "Suspend runs at once, Restart asks and then runs" {
    var menu = enabledMenu(true);
    _ = menu.command(.show, .{});
    _ = menu.handleKey(power_state.symbols.right);
    const suspended = menu.handleKey(power_state.symbols.return_key);
    try testing.expectEqual(@as(?Action, .suspend_session), suspended.run);
    try testing.expect(menu.view() == null);

    _ = menu.command(.show, .{});
    for (0..3) |_| _ = menu.handleKey(power_state.symbols.right);
    const asked = menu.handleKey(power_state.symbols.return_key);
    try testing.expect(asked.run == null and asked.changed);
    try testing.expectEqual(power_state.Mode.confirm, menu.view().?.mode);
    const confirmed = menu.handleKey(power_state.symbols.return_key);
    try testing.expectEqual(@as(?Action, .restart), confirmed.run);
}

test "without confirm Restart runs at once" {
    var menu = enabledMenu(false);
    _ = menu.command(.show, .{});
    for (0..3) |_| _ = menu.handleKey(power_state.symbols.right);
    try testing.expectEqual(@as(?Action, .restart), menu.handleKey(power_state.symbols.return_key).run);
}

test "a click on a button runs it, on the backdrop closes" {
    var menu = enabledMenu(true);
    _ = menu.command(.show, .{});
    try testing.expect(!menu.handlePointer(.{ .press = .panel }).changed);
    try testing.expect(menu.handlePointer(.{ .hover = .{ .button = 2 } }).changed);
    try testing.expect(!menu.handlePointer(.{ .hover = .{ .button = 2 } }).changed);
    const clicked = menu.handlePointer(.{ .press = .{ .button = 1 } });
    try testing.expectEqual(@as(?Action, .suspend_session), clicked.run);
    _ = menu.command(.show, .{});
    try testing.expect(menu.handlePointer(.{ .press = .outside }).changed);
    try testing.expect(!menu.is_open);
}

test "a surface closed by the compositor closes the menu" {
    var menu = enabledMenu(true);
    _ = menu.command(.show, .{});
    menu.surfaceGone();
    try testing.expect(menu.view() == null);
}

test "turning the menu off closes it" {
    var menu = enabledMenu(true);
    _ = menu.command(.show, .{});
    menu.sync(&schema.Config{});
    try testing.expect(menu.view() == null);
}
