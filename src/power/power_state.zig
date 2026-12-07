// SPDX-License-Identifier: GPL-3.0-or-later
//! What the power menu shows and what each key does to it: the five session
//! actions, which one is selected, and the confirm step that asks again
//! before an action that ends the session. Pure: no Wayland, no D-Bus, so
//! every rule is tested here.

const std = @import("std");

/// The session actions, in the order of the buttons.
pub const Action = enum {
    lock,
    suspend_session,
    logout,
    restart,
    shutdown,

    /// The word the log lines and the confirm question use.
    pub fn logName(self: Action) []const u8 {
        return switch (self) {
            .lock => "lock",
            .suspend_session => "suspend",
            .logout => "logout",
            .restart => "restart",
            .shutdown => "shutdown",
        };
    }

    /// The text under the button.
    pub fn label(self: Action) []const u8 {
        return switch (self) {
            .lock => "Lock",
            .suspend_session => "Suspend",
            .logout => "Log out",
            .restart => "Restart",
            .shutdown => "Shut down",
        };
    }

    /// The icon font ligature drawn on the button.
    pub fn iconName(self: Action) []const u8 {
        return switch (self) {
            .lock => "lock",
            .suspend_session => "bedtime",
            .logout => "logout",
            .restart => "refresh",
            .shutdown => "power_settings_new",
        };
    }

    /// True for the actions that end the session and so are confirmed.
    pub fn endsSession(self: Action) bool {
        return switch (self) {
            .logout, .restart, .shutdown => true,
            .lock, .suspend_session => false,
        };
    }
};

/// How many actions there are.
pub const action_count = @typeInfo(Action).@"enum".field_names.len;

/// Which actions the system allows; a dimmed button does nothing.
pub const Availability = struct {
    allowed: [action_count]bool = @splat(true),

    /// True when `action` may run.
    pub fn allows(self: Availability, action: Action) bool {
        return self.allowed[@backingInt(action)];
    }
};

/// The two buttons of the confirm step.
pub const confirm_cancel_index = 0;
pub const confirm_accept_index = 1;
pub const confirm_button_count = 2;

/// Which step the menu is on.
pub const Mode = enum { choose, confirm };

/// The `XKB_KEY_*` symbols the menu reacts to.
pub const symbols = struct {
    pub const escape: u32 = 0xff1b;
    pub const return_key: u32 = 0xff0d;
    pub const keypad_enter: u32 = 0xff8d;
    pub const space: u32 = 0x20;
    pub const left: u32 = 0xff51;
    pub const right: u32 = 0xff53;
    pub const tab: u32 = 0xff09;
    pub const shift_tab: u32 = 0xfe20;
};

/// True for the keys that move the selection; only these repeat while held,
/// so holding Enter on "Restart" cannot also answer its confirm question.
pub fn isMovementKey(symbol: u32) bool {
    return switch (symbol) {
        symbols.left, symbols.right, symbols.tab, symbols.shift_tab => true,
        else => false,
    };
}

/// What a key or click led to.
pub const Effect = union(enum) {
    none,
    /// The menu looks different now.
    redraw,
    /// The confirm step began for this action.
    ask: Action,
    /// Run this action; the menu closes.
    run: Action,
    /// Close the menu.
    close,
};

/// The menu's step and selection.
pub const State = struct {
    mode: Mode = .choose,
    /// Button index: an action in `choose`, cancel or confirm in `confirm`.
    selected: usize = 0,
    /// The action being confirmed; meaningful only in `confirm`.
    pending: Action = .lock,
    availability: Availability = .{},
    /// Ask before the actions that end the session (`[power] confirm`).
    ask_first: bool = true,

    /// Starts over on the first button for a freshly opened menu.
    pub fn reset(self: *State, availability: Availability, ask_first: bool) void {
        self.* = .{ .availability = availability, .ask_first = ask_first };
    }

    /// How many buttons the current step has.
    pub fn buttonCount(self: *const State) usize {
        return switch (self.mode) {
            .choose => action_count,
            .confirm => confirm_button_count,
        };
    }

    /// Selects button `index`. True when the selection changed.
    pub fn select(self: *State, index: usize) bool {
        if (index >= self.buttonCount() or index == self.selected) return false;
        self.selected = index;
        return true;
    }

    /// Applies one key press and says what it led to.
    pub fn handleKey(self: *State, symbol: u32) Effect {
        return switch (symbol) {
            symbols.escape => self.cancel(),
            symbols.return_key, symbols.keypad_enter, symbols.space => self.activate(),
            symbols.left, symbols.shift_tab => self.step(.backward),
            symbols.right, symbols.tab => self.step(.forward),
            else => .none,
        };
    }

    /// Runs the selected button: starts the confirm step, runs an action,
    /// or answers the confirm question.
    pub fn activate(self: *State) Effect {
        switch (self.mode) {
            .choose => return self.activateAction(@fromBackingInt(@intCast(self.selected))),
            .confirm => {
                if (self.selected == confirm_accept_index) return .{ .run = self.pending };
                return self.backToChoose();
            },
        }
    }

    fn activateAction(self: *State, action: Action) Effect {
        if (!self.availability.allows(action)) return .none;
        if (!self.ask_first or !action.endsSession()) return .{ .run = action };
        self.mode = .confirm;
        self.pending = action;
        self.selected = confirm_accept_index;
        return .{ .ask = action };
    }

    // Escape leaves the confirm step first, then closes.
    fn cancel(self: *State) Effect {
        if (self.mode == .confirm) return self.backToChoose();
        return .close;
    }

    fn backToChoose(self: *State) Effect {
        self.mode = .choose;
        self.selected = @backingInt(self.pending);
        return .redraw;
    }

    const Direction = enum { backward, forward };

    // Wraps round, so a short row never needs more than a few presses.
    fn step(self: *State, direction: Direction) Effect {
        const count = self.buttonCount();
        self.selected = switch (direction) {
            .forward => (self.selected + 1) % count,
            .backward => (self.selected + count - 1) % count,
        };
        return .redraw;
    }
};

const testing = std.testing;

test "a new menu selects Lock and moves with the arrows, wrapping" {
    var state = State{};
    try testing.expectEqual(@as(usize, 0), state.selected);
    try testing.expectEqual(Effect.redraw, state.handleKey(symbols.right));
    try testing.expectEqual(@as(usize, 1), state.selected);
    try testing.expectEqual(Effect.redraw, state.handleKey(symbols.left));
    try testing.expectEqual(Effect.redraw, state.handleKey(symbols.left));
    try testing.expectEqual(@as(usize, action_count - 1), state.selected);
    try testing.expectEqual(Effect.redraw, state.handleKey(symbols.tab));
    try testing.expectEqual(@as(usize, 0), state.selected);
    try testing.expectEqual(Effect.redraw, state.handleKey(symbols.shift_tab));
    try testing.expectEqual(@as(usize, action_count - 1), state.selected);
}

test "an action that does not end the session runs at once" {
    var state = State{};
    _ = state.handleKey(symbols.right);
    const effect = state.handleKey(symbols.return_key);
    try testing.expectEqual(Effect{ .run = .suspend_session }, effect);
    try testing.expectEqual(Effect{ .run = .suspend_session }, state.handleKey(symbols.space));
}

test "restart asks first, escape returns, confirm runs" {
    var state = State{};
    state.selected = @backingInt(Action.restart);
    try testing.expectEqual(Effect{ .ask = .restart }, state.handleKey(symbols.return_key));
    try testing.expectEqual(Mode.confirm, state.mode);
    try testing.expectEqual(@as(usize, confirm_accept_index), state.selected);
    try testing.expectEqual(Effect.redraw, state.handleKey(symbols.escape));
    try testing.expectEqual(Mode.choose, state.mode);
    try testing.expectEqual(@as(usize, @backingInt(Action.restart)), state.selected);
    _ = state.handleKey(symbols.return_key);
    try testing.expectEqual(Effect{ .run = .restart }, state.handleKey(symbols.return_key));
}

test "choosing Cancel in the confirm step goes back without running" {
    var state = State{};
    state.selected = @backingInt(Action.shutdown);
    _ = state.handleKey(symbols.return_key);
    try testing.expectEqual(Effect.redraw, state.handleKey(symbols.left));
    try testing.expectEqual(@as(usize, confirm_cancel_index), state.selected);
    try testing.expectEqual(Effect.redraw, state.handleKey(symbols.return_key));
    try testing.expectEqual(Mode.choose, state.mode);
}

test "escape closes from the first step" {
    var state = State{};
    try testing.expectEqual(Effect.close, state.handleKey(symbols.escape));
}

test "without confirm every action runs at once" {
    var state = State{};
    state.reset(.{}, false);
    state.selected = @backingInt(Action.restart);
    try testing.expectEqual(Effect{ .run = .restart }, state.handleKey(symbols.return_key));
}

test "a button the system refuses does nothing" {
    var state = State{};
    var availability = Availability{};
    availability.allowed[@backingInt(Action.shutdown)] = false;
    state.reset(availability, true);
    state.selected = @backingInt(Action.shutdown);
    try testing.expectEqual(Effect.none, state.handleKey(symbols.return_key));
    try testing.expectEqual(Mode.choose, state.mode);
}

test "select stays inside the buttons of the step" {
    var state = State{};
    try testing.expect(state.select(3));
    try testing.expect(!state.select(3));
    try testing.expect(!state.select(action_count));
    state.selected = @backingInt(Action.logout);
    _ = state.activate();
    try testing.expect(!state.select(confirm_button_count));
    try testing.expect(state.select(confirm_cancel_index));
}

test "only the movement keys repeat" {
    try testing.expect(isMovementKey(symbols.right));
    try testing.expect(isMovementKey(symbols.shift_tab));
    try testing.expect(!isMovementKey(symbols.return_key));
    try testing.expect(!isMovementKey(symbols.escape));
}

test "unknown keys do nothing" {
    var state = State{};
    try testing.expectEqual(Effect.none, state.handleKey('x'));
}
