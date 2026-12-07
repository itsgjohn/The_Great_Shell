// SPDX-License-Identifier: GPL-3.0-or-later
//! The lock screen's behaviour without any I/O: whether the screen is
//! locked, the typed password, the line under the field, and what keys and
//! check results lead to. The caller starts the PAM check when this says
//! `submit` and unlocks when it says `unlock`.

const std = @import("std");
const PasswordField = @import("../password_field/password_field.zig").PasswordField;
const FailureDelay = @import("failure_delay.zig").FailureDelay;
const AuthResult = @import("auth_protocol.zig").AuthResult;

/// The `XKB_KEY_*` symbols the lock screen reacts to.
pub const symbols = struct {
    pub const return_key: u32 = 0xff0d;
    pub const keypad_enter: u32 = 0xff8d;
    pub const escape: u32 = 0xff1b;
    pub const backspace: u32 = 0xff08;
    pub const letter_u: u32 = 0x75;
};

/// Where the lock is.
pub const Phase = enum {
    /// Not locked; nothing is shown.
    unlocked,
    /// The compositor was asked to lock and has not answered yet.
    locking,
    /// The compositor holds the screen locked.
    locked,
};

/// The line under the password field.
pub const Status = enum {
    none,
    /// A PAM check is running; keys are ignored.
    checking,
    wrong_password,
    /// Too many wrong passwords; the next try must wait.
    waiting,
    /// The check itself broke (timeout, no PAM).
    check_failed,
};

/// One key press, as the lock screen needs it.
pub const KeyInput = struct {
    symbol: u32,
    /// What the key types; empty for keys that type nothing.
    text: []const u8 = "",
    ctrl: bool = false,
    alt: bool = false,
    caps_lock: bool = false,
};

/// What a key or a check result asks the caller to do.
pub const Effect = enum {
    none,
    /// What the screen shows changed.
    redraw,
    /// Start a PAM check of `field`; the screen shows "checking".
    submit,
    /// The password was right: unlock.
    unlock,
};

/// The lock screen's state.
pub const State = struct {
    phase: Phase = .unlocked,
    field: PasswordField = .{},
    status: Status = .none,
    delay: FailureDelay = .{},
    caps_lock: bool = false,

    /// Starts a lock: the compositor has been asked.
    pub fn beginLock(self: *State) void {
        self.phase = .locking;
        self.status = .none;
        _ = self.field.clear();
    }

    /// The compositor locked the screen.
    pub fn lockConfirmed(self: *State) void {
        if (self.phase == .locking) self.phase = .locked;
    }

    /// Back to unlocked: after a correct password, or when the compositor
    /// refused or ended the lock. Wipes the field.
    pub fn end(self: *State) void {
        self.phase = .unlocked;
        self.status = .none;
        _ = self.field.clear();
    }

    /// True from the request to lock until the unlock.
    pub fn isActive(self: *const State) bool {
        return self.phase != .unlocked;
    }

    /// Handles one key press or repeat at monotonic time `now_ms`.
    pub fn handleKey(self: *State, key: KeyInput, now_ms: i64) Effect {
        if (!self.isActive() or self.status == .checking) return .none;
        const caps_changed = self.caps_lock != key.caps_lock;
        self.caps_lock = key.caps_lock;
        const effect = self.editField(key, now_ms);
        if (effect == .none and caps_changed) return .redraw;
        return effect;
    }

    fn editField(self: *State, key: KeyInput, now_ms: i64) Effect {
        switch (key.symbol) {
            symbols.return_key, symbols.keypad_enter => return self.submit(now_ms),
            symbols.escape => return self.clearField(),
            symbols.backspace => return redrawIf(self.field.deleteLast()),
            else => {},
        }
        if (key.ctrl and key.symbol == symbols.letter_u) return self.clearField();
        if (key.ctrl or key.alt or key.text.len == 0) return .none;
        return redrawIf(self.field.append(key.text));
    }

    fn clearField(self: *State) Effect {
        const cleared = self.field.clear();
        const had_status = self.status != .none;
        self.status = .none;
        return redrawIf(cleared or had_status);
    }

    fn submit(self: *State, now_ms: i64) Effect {
        if (self.field.len == 0) return .none;
        if (self.delay.waitLeftMs(now_ms) != null) {
            self.status = .waiting;
            return .redraw;
        }
        self.status = .checking;
        return .submit;
    }

    /// Takes the verdict of the running check. The field is wiped whatever
    /// it says.
    pub fn checkFinished(self: *State, result: AuthResult, now_ms: i64) Effect {
        if (self.status != .checking) return .none;
        _ = self.field.clear();
        switch (result) {
            .accepted => {
                self.delay.reset();
                self.end();
                return .unlock;
            },
            .rejected => {
                self.delay.recordFailure(now_ms);
                self.status = .wrong_password;
            },
            .failed => self.status = .check_failed,
        }
        return .redraw;
    }

    /// Clears a "waiting" line once the delay is over. True when it changed.
    pub fn delayPassed(self: *State, now_ms: i64) bool {
        if (self.status != .waiting or self.delay.waitLeftMs(now_ms) != null) return false;
        self.status = .none;
        return true;
    }
};

fn redrawIf(changed: bool) Effect {
    return if (changed) .redraw else .none;
}

const testing = std.testing;
const failure_delay = @import("failure_delay.zig");

fn lockedState() State {
    var state = State{};
    state.beginLock();
    state.lockConfirmed();
    return state;
}

fn typeText(state: *State, text: []const u8) void {
    _ = state.handleKey(.{ .symbol = 'x', .text = text }, 0);
}

test "keys do nothing while unlocked" {
    var state = State{};
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = 'a', .text = "a" }, 0));
    try testing.expectEqual(@as(usize, 0), state.field.len);
}

test "typing, backspace, Ctrl+U and Escape edit the field" {
    var state = lockedState();
    typeText(&state, "abc");
    try testing.expectEqual(Effect.redraw, state.handleKey(.{ .symbol = symbols.backspace }, 0));
    try testing.expectEqualStrings("ab", state.field.slice());
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = 'v', .text = "v", .ctrl = true }, 0));
    try testing.expectEqual(Effect.redraw, state.handleKey(.{ .symbol = symbols.letter_u, .ctrl = true }, 0));
    try testing.expectEqual(@as(usize, 0), state.field.len);
    typeText(&state, "z");
    try testing.expectEqual(Effect.redraw, state.handleKey(.{ .symbol = symbols.escape }, 0));
    try testing.expectEqual(@as(usize, 0), state.field.len);
}

test "Enter submits a typed password and keys wait for the verdict" {
    var state = lockedState();
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = symbols.return_key }, 0));
    typeText(&state, "ryoku-test");
    try testing.expectEqual(Effect.submit, state.handleKey(.{ .symbol = symbols.return_key }, 0));
    try testing.expectEqual(Status.checking, state.status);
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = 'a', .text = "a" }, 0));
    try testing.expectEqual(Effect.unlock, state.checkFinished(.accepted, 0));
    try testing.expectEqual(Phase.unlocked, state.phase);
    try testing.expectEqual(@as(usize, 0), state.field.len);
}

test "a wrong password stays locked, says so and wipes the field" {
    var state = lockedState();
    typeText(&state, "nope");
    _ = state.handleKey(.{ .symbol = symbols.keypad_enter }, 0);
    try testing.expectEqual(Effect.redraw, state.checkFinished(.rejected, 0));
    try testing.expectEqual(Phase.locked, state.phase);
    try testing.expectEqual(Status.wrong_password, state.status);
    try testing.expectEqual(@as(usize, 0), state.field.len);
    try testing.expectEqual(Effect.none, state.checkFinished(.accepted, 0));
    try testing.expectEqual(Phase.locked, state.phase);
}

test "a broken check stays locked and says so" {
    var state = lockedState();
    typeText(&state, "pw");
    _ = state.handleKey(.{ .symbol = symbols.return_key }, 0);
    try testing.expectEqual(Effect.redraw, state.checkFinished(.failed, 0));
    try testing.expectEqual(Status.check_failed, state.status);
    try testing.expectEqual(Phase.locked, state.phase);
}

test "after too many wrong passwords the next try waits" {
    var state = lockedState();
    for (0..failure_delay.failures_before_delay) |_| {
        typeText(&state, "nope");
        try testing.expectEqual(Effect.submit, state.handleKey(.{ .symbol = symbols.return_key }, 100));
        _ = state.checkFinished(.rejected, 100);
    }
    typeText(&state, "again");
    try testing.expectEqual(Effect.redraw, state.handleKey(.{ .symbol = symbols.return_key }, 200));
    try testing.expectEqual(Status.waiting, state.status);
    try testing.expect(!state.delayPassed(200));
    try testing.expect(state.delayPassed(100 + failure_delay.retry_delay_ms));
    try testing.expectEqual(Effect.submit, state.handleKey(.{ .symbol = symbols.return_key }, 100 + failure_delay.retry_delay_ms));
}

test "a caps lock change redraws even without text" {
    var state = lockedState();
    try testing.expectEqual(Effect.redraw, state.handleKey(.{ .symbol = 0xffe5, .caps_lock = true }, 0));
    try testing.expect(state.caps_lock);
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = 0xffe5, .caps_lock = true }, 0));
}
