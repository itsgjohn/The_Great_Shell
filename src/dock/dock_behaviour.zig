// SPDX-License-Identifier: GPL-3.0-or-later
//! The dock's timing rules, without clocks or surfaces: which item is
//! hovered, when its tooltip shows, whether the menu is open, and when an
//! auto-hiding dock hides. Times are passed in, so tests need no waiting.
//!
//! The tooltip shows after the pointer rests on an item for `tooltip_delay_ms`.
//! Once the pointer is on neither the dock nor the menu for `away_grace_ms`,
//! the menu closes and an auto-hiding dock hides. The trigger strip at the
//! edge brings a hidden dock back at once.

const std = @import("std");
const dock_input = @import("dock_input.zig");

const Place = dock_input.Place;

/// How long the pointer rests on an item before its name shows.
pub const tooltip_delay_ms = 500;
/// How long the pointer may be away before the menu closes and the dock hides.
pub const away_grace_ms = 600;
/// After the trigger brings the dock back, how long the pointer has to
/// move from the screen edge onto it.
pub const reveal_grace_ms = 1500;

/// The state. Plain data; make with `.{}`.
pub const Behaviour = struct {
    auto_hide: bool = false,
    on_dock: bool = false,
    on_menu: bool = false,
    /// The item under the pointer.
    hovered: ?usize = null,
    /// The item whose tooltip is shown.
    tooltip: ?usize = null,
    tooltip_due_ms: ?i64 = null,
    /// The menu row under the pointer.
    menu_row: ?usize = null,
    menu_open: bool = false,
    hidden: bool = false,
    away_due_ms: ?i64 = null,

    /// Starts over with `auto_hide`; an auto-hiding dock shows first and
    /// hides once the grace runs out without the pointer on it.
    pub fn reset(self: *Behaviour, auto_hide: bool, now_ms: i64) void {
        self.* = .{ .auto_hide = auto_hide };
        if (auto_hide) self.away_due_ms = now_ms + away_grace_ms;
    }

    /// The pointer is on the dock over `item` (null between items).
    pub fn hoverDock(self: *Behaviour, item: ?usize, now_ms: i64) void {
        self.on_dock = true;
        self.away_due_ms = null;
        if (self.hovered == item) return;
        self.hovered = item;
        self.tooltip = null;
        self.tooltip_due_ms = if (item != null and !self.menu_open) now_ms + tooltip_delay_ms else null;
    }

    /// The pointer is on the menu over `row` (null between rows).
    pub fn hoverMenu(self: *Behaviour, row: ?usize) void {
        self.on_menu = true;
        self.away_due_ms = null;
        self.menu_row = row;
    }

    /// The pointer reached the trigger strip: a hidden dock comes back. It
    /// hides again unless the pointer moves onto it within the grace.
    pub fn hoverTrigger(self: *Behaviour, now_ms: i64) void {
        if (!self.hidden) return;
        self.hidden = false;
        self.away_due_ms = now_ms + reveal_grace_ms;
    }

    /// The pointer left `place`.
    pub fn leave(self: *Behaviour, place: Place, now_ms: i64) void {
        switch (place) {
            .dock => {
                self.on_dock = false;
                self.hovered = null;
                self.tooltip = null;
                self.tooltip_due_ms = null;
            },
            .menu => {
                self.on_menu = false;
                self.menu_row = null;
            },
            .trigger => return,
        }
        self.startAwayGrace(now_ms);
    }

    /// Opens the menu; the tooltip makes way for it.
    pub fn openMenu(self: *Behaviour) void {
        self.menu_open = true;
        self.tooltip = null;
        self.tooltip_due_ms = null;
    }

    /// Closes the menu. Its surface goes, so the pointer is no longer on it.
    pub fn closeMenu(self: *Behaviour, now_ms: i64) void {
        self.menu_open = false;
        self.on_menu = false;
        self.menu_row = null;
        self.startAwayGrace(now_ms);
    }

    /// The earliest deadline, for the timer; null when nothing waits.
    pub fn deadline(self: *const Behaviour) ?i64 {
        const tooltip_due = self.tooltip_due_ms orelse return self.away_due_ms;
        const away_due = self.away_due_ms orelse return tooltip_due;
        return @min(tooltip_due, away_due);
    }

    /// Acts on the deadlines that have passed by `now_ms`.
    pub fn timerFired(self: *Behaviour, now_ms: i64) void {
        if (self.tooltip_due_ms) |due| {
            if (due <= now_ms) {
                self.tooltip_due_ms = null;
                self.tooltip = self.hovered;
            }
        }
        const away_due = self.away_due_ms orelse return;
        if (away_due > now_ms) return;
        self.away_due_ms = null;
        if (self.on_dock or self.on_menu) return;
        self.menu_open = false;
        self.menu_row = null;
        if (self.auto_hide) self.hidden = true;
    }

    // Waits out the grace when the pointer is on nothing that keeps the
    // dock up and something would change at its end.
    fn startAwayGrace(self: *Behaviour, now_ms: i64) void {
        if (self.on_dock or self.on_menu) return;
        if (!self.menu_open and (!self.auto_hide or self.hidden)) return;
        self.away_due_ms = now_ms + away_grace_ms;
    }
};

const testing = std.testing;

test "resting on an item shows its tooltip after the delay" {
    var behaviour = Behaviour{};
    behaviour.hoverDock(2, 1000);
    try testing.expectEqual(@as(?i64, 1000 + tooltip_delay_ms), behaviour.deadline());
    behaviour.timerFired(1000 + tooltip_delay_ms);
    try testing.expectEqual(@as(?usize, 2), behaviour.tooltip);
    behaviour.hoverDock(1, 1600);
    try testing.expectEqual(@as(?usize, null), behaviour.tooltip);
    behaviour.leave(.dock, 1700);
    try testing.expectEqual(@as(?i64, null), behaviour.deadline());
}

test "an auto-hiding dock hides after the grace and the trigger brings it back" {
    var behaviour = Behaviour{};
    behaviour.reset(true, 0);
    behaviour.timerFired(away_grace_ms - 1);
    try testing.expect(!behaviour.hidden);
    behaviour.timerFired(away_grace_ms);
    try testing.expect(behaviour.hidden);
    behaviour.hoverTrigger(5000);
    try testing.expect(!behaviour.hidden);
    behaviour.hoverDock(0, 5100);
    behaviour.timerFired(5000 + reveal_grace_ms);
    try testing.expect(!behaviour.hidden);
    behaviour.leave(.dock, 6000);
    behaviour.timerFired(6000 + away_grace_ms);
    try testing.expect(behaviour.hidden);
}

test "an open menu keeps the dock up and closes when the pointer goes away" {
    var behaviour = Behaviour{};
    behaviour.reset(true, 0);
    behaviour.hoverDock(0, 10);
    behaviour.openMenu();
    behaviour.leave(.dock, 100);
    behaviour.hoverMenu(1);
    behaviour.timerFired(100 + away_grace_ms);
    try testing.expect(behaviour.menu_open and !behaviour.hidden);
    behaviour.leave(.menu, 2000);
    behaviour.timerFired(2000 + away_grace_ms);
    try testing.expect(!behaviour.menu_open and behaviour.hidden);
}

test "a dock that does not hide waits for nothing once the menu is shut" {
    var behaviour = Behaviour{};
    behaviour.hoverDock(0, 0);
    behaviour.openMenu();
    try testing.expectEqual(@as(?i64, null), behaviour.deadline());
    behaviour.closeMenu(50);
    try testing.expectEqual(@as(?i64, null), behaviour.deadline());
    behaviour.leave(.dock, 60);
    try testing.expectEqual(@as(?i64, null), behaviour.deadline());
}
