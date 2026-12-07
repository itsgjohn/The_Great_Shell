// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the power menu into the loop: it follows `[power]`, answers the
//! `power toggle|show|hide` commands, takes the keys and clicks the menu's
//! surface delivers, runs the action the menu hands back (or passes Lock on
//! to the lock screen, see `takeLockRequest`), and gives the bars
//! what the panel shows. It needs no poll slots: keys come over the Wayland
//! connection, and the key repeat timer belongs to the panel's keyboard.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const overlay_shows = @import("../overlays/overlay_shows.zig");
const poll_slot = @import("poll_slot.zig");
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const power_menu = @import("../power/power_menu.zig");
const power_actions = @import("../power/power_actions.zig");
const power_state = @import("../power/power_state.zig");

const usage_reply = "err usage: power toggle|show|hide\n";
const ok_reply = "ok\n";
const disabled_reply = "disabled\n";

/// The power menu as a loop source (see `sources.zig`).
pub const PowerSource = struct {
    /// Keys and clicks arrive through the Wayland connection.
    pub const slot_count = 0;

    io: std.Io,
    allocator: std.mem.Allocator,
    environment: power_actions.Environment,
    menu: power_menu.PowerMenu = .{},
    /// `[lock]`, to know whether Lock goes to the shell's own lock screen.
    lock_settings: schema.Lock = .{},
    /// What the menu asked of the lock screen, until the loop takes it.
    lock_request: ?power_actions.LockRequest = null,

    /// A closed source; `sync` sets it up.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: power_actions.Environment) PowerSource {
        return .{ .io = io, .allocator = allocator, .environment = environment };
    }

    /// Follows the `[power]` settings.
    pub fn sync(self: *PowerSource, config: *const schema.Config) void {
        self.menu.sync(config);
        self.lock_settings = config.lock;
    }

    /// What the menu asked of the lock screen since the last call, if anything.
    pub fn takeLockRequest(self: *PowerSource) ?power_actions.LockRequest {
        const request = self.lock_request;
        self.lock_request = null;
        return request;
    }

    /// Hides the menu.
    pub fn close(self: *PowerSource) void {
        self.menu.sync(&schema.Config{});
    }

    /// Nothing to poll.
    pub fn setPollFds(_: *PowerSource, _: *[slot_count]posix.pollfd) i32 {
        return poll_slot.wait_forever;
    }

    /// Nothing to handle: keys and commands come in by other ways.
    pub fn process(_: *PowerSource, _: *const [slot_count]posix.pollfd) bool {
        return false;
    }

    /// Hands the panel what the menu shows (nothing while closed).
    pub fn show(self: *const PowerSource, bars: *BarSet) void {
        overlay_shows.showPower(bars, self.menu.view());
    }

    /// The compositor closed the menu's surface: mark the menu closed and
    /// hand the panel the empty view.
    pub fn surfaceGone(self: *PowerSource, bars: *BarSet) void {
        self.menu.surfaceGone();
        self.show(bars);
    }

    /// Runs `power <argument>` and returns the reply line. What the system
    /// allows is asked only when the command opens the menu.
    pub fn reply(self: *PowerSource, argument: ?[]const u8) []const u8 {
        const word = argument orelse return usage_reply;
        const verb = std.meta.stringToEnum(power_menu.Verb, word) orelse return usage_reply;
        const availability = if (self.menu.wouldOpen(verb)) power_actions.queryAvailability() else power_state.Availability{};
        return switch (self.menu.command(verb, availability)) {
            .done => ok_reply,
            .disabled => disabled_reply,
        };
    }

    /// Handles one keyboard event. True when the panel must be shown the
    /// menu again.
    pub fn handleKey(self: *PowerSource, event: KeyEvent) bool {
        const key = switch (event) {
            .key => |key| key,
            .enter, .leave => return false,
        };
        if (key.state == .released) return false;
        if (key.state == .repeated and !power_state.isMovementKey(key.symbol)) return false;
        return self.finish(self.menu.handleKey(key.symbol));
    }

    /// Handles what the pointer did on the menu. True when the panel must be
    /// shown the menu again.
    pub fn handlePointer(self: *PowerSource, input: power_menu.PointerInput) bool {
        return self.finish(self.menu.handlePointer(input));
    }

    // Runs the action the menu closed for, if any.
    fn finish(self: *PowerSource, outcome: power_menu.Outcome) bool {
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
    var source = PowerSource.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();
    try std.testing.expectEqualStrings(disabled_reply, source.reply("show"));
    try std.testing.expectEqualStrings(usage_reply, source.reply("bogus"));
    try std.testing.expectEqualStrings(usage_reply, source.reply(null));
    try std.testing.expectEqualStrings(disabled_reply, source.reply("hide"));
}
