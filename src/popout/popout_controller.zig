// SPDX-License-Identifier: GPL-3.0-or-later
//! When a popout opens and closes. Hovering a trigger opens its popout after
//! a short delay; leaving both the trigger and the card closes it after a
//! grace delay, so the pointer can cross the gap between them. A click on
//! the trigger pins the popout open until the trigger is clicked again, the
//! bar is clicked elsewhere or the card's close spot is clicked.
//!
//! Plain logic without clocks or surfaces: the caller passes the time in
//! milliseconds and arms a timer for `deadline_ms`.

const std = @import("std");
const popout_kind = @import("popout_kind.zig");

const Trigger = popout_kind.Trigger;
const Target = popout_kind.Target;

/// How long the pointer rests on a trigger before its popout opens.
pub const open_delay_ms = 200;
/// How long a hovered popout stays after the pointer left it and its trigger.
pub const close_grace_ms = 300;

/// Where the popout is in its life.
pub const State = union(enum) {
    closed,
    /// The pointer rests on this trigger; it opens at the deadline.
    opening: Trigger,
    /// Open because the pointer is (or just was) over it or its trigger.
    hovered: Trigger,
    /// Open until clicked shut; the pointer may go anywhere.
    pinned: Trigger,
};

/// The popout state and the one timer it needs.
pub const Controller = struct {
    state: State = .closed,
    /// What the pointer was over at the last `pointerOver`.
    hover: Target = .none,
    /// When `timerFired` should next act, in the caller's milliseconds.
    deadline_ms: ?i64 = null,

    /// The popout that should be on screen, or null for none.
    pub fn wanted(self: *const Controller) ?Trigger {
        return switch (self.state) {
            .closed, .opening => null,
            .hovered, .pinned => |trigger| trigger,
        };
    }

    /// Follows the pointer to `target`. Only a change of place counts, so
    /// motion inside one module does nothing.
    pub fn pointerOver(self: *Controller, target: Target, now_ms: i64) void {
        if (target.same(self.hover)) return;
        self.hover = target;
        switch (self.state) {
            .closed => self.startOpening(target, now_ms),
            .opening => self.startOpening(target, now_ms),
            .hovered => |trigger| self.followHovered(trigger, target, now_ms),
            .pinned => {},
        }
    }

    /// Acts on the deadline once `now_ms` has reached it.
    pub fn timerFired(self: *Controller, now_ms: i64) void {
        const deadline = self.deadline_ms orelse return;
        if (now_ms < deadline) return;
        self.deadline_ms = null;
        switch (self.state) {
            .opening => |trigger| self.state = .{ .hovered = trigger },
            .hovered => self.state = .closed,
            .closed, .pinned => {},
        }
    }

    /// A click on `trigger`: pins its popout, or closes it when it was
    /// already pinned.
    pub fn pressTrigger(self: *Controller, trigger: Trigger) void {
        self.deadline_ms = null;
        if (self.state == .pinned and self.state.pinned.same(trigger)) {
            self.state = .closed;
            return;
        }
        self.state = .{ .pinned = trigger };
    }

    /// A click somewhere that closes any popout: elsewhere on the bar, or
    /// on the card's close spot.
    pub fn close(self: *Controller) void {
        self.state = .closed;
        self.deadline_ms = null;
    }

    fn startOpening(self: *Controller, target: Target, now_ms: i64) void {
        switch (target) {
            .trigger => |trigger| {
                self.state = .{ .opening = trigger };
                self.deadline_ms = now_ms + open_delay_ms;
            },
            .none, .card => self.close(),
        }
    }

    fn followHovered(self: *Controller, open: Trigger, target: Target, now_ms: i64) void {
        switch (target) {
            .card => self.deadline_ms = null,
            .none => self.deadline_ms = now_ms + close_grace_ms,
            .trigger => |trigger| {
                // Moving along the bar to another trigger swaps at once.
                if (!trigger.same(open)) self.state = .{ .hovered = trigger };
                self.deadline_ms = null;
            },
        }
    }
};

const testing = std.testing;
const battery: Trigger = .{ .kind = .battery, .bar_index = 0, .centre_x = 100 };
const battery_on_second_bar: Trigger = .{ .kind = .battery, .bar_index = 1, .centre_x = 100 };

test "hovering a trigger opens its popout after the delay" {
    var controller = Controller{};
    controller.pointerOver(.{ .trigger = battery }, 1000);
    try testing.expect(controller.wanted() == null);
    try testing.expectEqual(@as(?i64, 1000 + open_delay_ms), controller.deadline_ms);
    controller.timerFired(1000 + open_delay_ms - 1);
    try testing.expect(controller.wanted() == null);
    controller.timerFired(1000 + open_delay_ms);
    try testing.expect(controller.wanted().?.same(battery));
    try testing.expect(controller.deadline_ms == null);
}

test "leaving before the delay opens nothing" {
    var controller = Controller{};
    controller.pointerOver(.{ .trigger = battery }, 0);
    controller.pointerOver(.none, 50);
    controller.timerFired(open_delay_ms);
    try testing.expect(controller.wanted() == null);
}

test "leaving closes after the grace delay unless the card is reached" {
    var controller = Controller{ .state = .{ .hovered = battery }, .hover = .{ .trigger = battery } };
    controller.pointerOver(.none, 0);
    controller.pointerOver(.card, 10);
    controller.timerFired(close_grace_ms);
    try testing.expect(controller.wanted() != null);
    controller.pointerOver(.none, 500);
    controller.timerFired(500 + close_grace_ms);
    try testing.expect(controller.wanted() == null);
}

test "hovering another trigger swaps the open popout at once" {
    var controller = Controller{ .state = .{ .hovered = battery }, .hover = .{ .trigger = battery } };
    controller.pointerOver(.{ .trigger = battery_on_second_bar }, 0);
    try testing.expectEqual(@as(usize, 1), controller.wanted().?.bar_index);
}

test "a click pins the popout and a second click closes it" {
    var controller = Controller{};
    controller.pointerOver(.{ .trigger = battery }, 0);
    controller.pressTrigger(battery);
    try testing.expect(controller.wanted() != null);
    controller.pointerOver(.none, 10);
    controller.timerFired(10 + close_grace_ms);
    try testing.expect(controller.wanted() != null);
    controller.pointerOver(.{ .trigger = battery }, 1000);
    controller.pressTrigger(battery);
    try testing.expect(controller.wanted() == null);
    // Still over the trigger, so the closed popout does not reopen.
    controller.pointerOver(.{ .trigger = battery }, 1100);
    try testing.expect(controller.deadline_ms == null);
}

test "a click elsewhere closes a pinned popout" {
    var controller = Controller{};
    controller.pressTrigger(battery);
    controller.close();
    try testing.expect(controller.wanted() == null);
}
