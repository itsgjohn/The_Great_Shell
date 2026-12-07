// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the power menu into the loop: it follows `[power]`, runs the
//! `power toggle|show|hide` commands, takes the keys and clicks the menu's
//! surface delivers, runs the action the menu hands back (or asks the lock
//! screen for Lock, see `leaveRequests`), and gives the bars
//! what the panel shows. It polls nothing: keys come over the Wayland
//! connection, and the key repeat timer belongs to the panel's keyboard.

const std = @import("std");
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const power_menu = @import("../power/power_menu.zig");
const power_actions = @import("../power/power_actions.zig");
const power_state = @import("../power/power_state.zig");
const RequestRouter = @import("request_router.zig").RequestRouter;

/// The power menu as a loop feature (see `sources.zig`).
pub const PowerFeature = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    environment: power_actions.Environment,
    menu: power_menu.PowerMenu = .{},
    /// `[lock]`, to know whether Lock goes to the shell's own lock screen.
    lock_settings: schema.Lock = .{},
    /// What the menu asked of the lock screen, until `leaveRequests` asks.
    lock_request: ?power_actions.LockRequest = null,

    /// A closed source; `sync` sets it up.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: power_actions.Environment) PowerFeature {
        return .{ .io = io, .allocator = allocator, .environment = environment };
    }

    /// Follows the `[power]` settings.
    pub fn sync(self: *PowerFeature, config: *const schema.Config) void {
        self.menu.sync(config);
        self.lock_settings = config.lock;
    }

    /// Asks for the lock the menu chose since the last call, if any.
    pub fn leaveRequests(self: *PowerFeature, router: *RequestRouter) void {
        const request = self.lock_request orelse return;
        self.lock_request = null;
        _ = router.push(.{ .lock = request });
    }

    /// Hides the menu.
    pub fn close(self: *PowerFeature) void {
        self.menu.sync(&schema.Config{});
    }

    /// Hands the panel what the menu shows (nothing while closed).
    pub fn show(self: *const PowerFeature, bars: *BarSet) void {
        bars.showOverlay(.power, self.menu.view());
    }

    /// The compositor closed the menu's surface: mark the menu closed and
    /// hand the panel the empty view.
    pub fn surfaceGone(self: *PowerFeature, bars: *BarSet) void {
        self.menu.surfaceGone();
        self.show(bars);
    }

    /// Runs `verb` on the menu (the `power` command). What the system
    /// allows is asked only when the verb opens the menu.
    pub fn command(self: *PowerFeature, verb: power_menu.Verb) power_menu.CommandResult {
        const availability = if (self.menu.wouldOpen(verb)) power_actions.queryAvailability() else power_state.Availability{};
        return self.menu.command(verb, availability);
    }

    /// Handles one pressed or repeated key. True when the panel must be shown the
    /// menu again.
    pub fn handleKey(self: *PowerFeature, key: KeyEvent.Key) bool {
        if (key.state == .repeated and !power_state.isMovementKey(key.symbol)) return false;
        return self.finish(self.menu.handleKey(key.symbol));
    }

    /// Handles what the pointer did on the menu. True when the panel must be
    /// shown the menu again.
    pub fn handlePointer(self: *PowerFeature, input: power_menu.PointerInput) bool {
        return self.finish(self.menu.handlePointer(input));
    }

    // Runs the action the menu closed for, if any.
    fn finish(self: *PowerFeature, outcome: power_menu.Outcome) bool {
        const action = outcome.run orelse return outcome.changed;
        if (power_actions.lockRequestFor(action, &self.lock_settings)) |request| {
            self.lock_request = request;
        } else {
            power_actions.perform(self.io, self.allocator, action, &self.menu.settings, self.environment);
        }
        return outcome.changed;
    }
};

test "the commands answer with their state" {
    var source = PowerFeature.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();
    try std.testing.expectEqual(power_menu.CommandResult.disabled, source.command(.show));
    try std.testing.expectEqual(power_menu.CommandResult.disabled, source.command(.hide));
}
