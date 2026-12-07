// SPDX-License-Identifier: GPL-3.0-or-later
//! The prompt card's behaviour without any I/O: the typed password (or the
//! new password and its confirmation), which field has the focus, the
//! checkbox, and what keys and clicks lead to. The caller sends the answer
//! when this says `submit` and tells the backend when it says `cancel`.
//! The fields are fixed buffers wiped with `secureZero`; nothing here logs.

const std = @import("std");
const PasswordField = @import("../password_field/password_field.zig").PasswordField;
const lock_state = @import("../lock/lock_state.zig");
const prompt_layout = @import("prompt_layout.zig");

/// The key input and symbols are the lock screen's.
pub const KeyInput = lock_state.KeyInput;
pub const symbols = lock_state.symbols;
const tab_key: u32 = 0xff09;

/// What the card asks for.
pub const Kind = enum {
    /// One password.
    password,
    /// A new password and a second field to type it again.
    new_password,
    /// A yes/no question: no field.
    yes_no,

    /// Password fields the card shows.
    pub fn fieldCount(self: Kind) usize {
        return switch (self) {
            .password => 1,
            .new_password => 2,
            .yes_no => 0,
        };
    }
};

/// What a key or click asks the caller to do.
pub const Effect = enum {
    none,
    /// What the card shows changed.
    redraw,
    /// The answer is ready: send `secret` (or yes).
    submit,
    /// The user gave up.
    cancel,
};

/// The card's state.
pub const State = struct {
    kind: Kind = .password,
    fields: [prompt_layout.max_fields]PasswordField = @splat(.{}),
    focus: usize = 0,
    /// The checkbox is ticked.
    choice: bool = false,
    /// The two new-password fields differed at the last try.
    mismatch: bool = false,

    /// Starts a new prompt of `kind`: wipes everything typed.
    pub fn begin(self: *State, kind: Kind, choice: bool) void {
        self.wipe();
        self.kind = kind;
        self.choice = choice;
    }

    /// Wipes what was typed and resets the focus.
    pub fn wipe(self: *State) void {
        for (&self.fields) |*field| _ = field.clear();
        self.focus = 0;
        self.mismatch = false;
    }

    /// The typed password; valid until the next change.
    pub fn secret(self: *const State) []const u8 {
        return self.fields[0].slice();
    }

    /// Handles one key press or repeat.
    pub fn handleKey(self: *State, key: KeyInput) Effect {
        switch (key.symbol) {
            symbols.escape => return .cancel,
            symbols.return_key, symbols.keypad_enter => return self.tryOk(),
            else => {},
        }
        if (self.kind == .yes_no) return .none;
        if (key.symbol == tab_key and self.kind == .new_password) return self.moveFocus(1 - self.focus);
        return self.editField(key);
    }

    /// Handles a click on `hit`.
    pub fn handleHit(self: *State, hit: prompt_layout.Hit) Effect {
        switch (hit) {
            .ok => return self.tryOk(),
            .cancel, .outside => return .cancel,
            .choice => {
                self.choice = !self.choice;
                return .redraw;
            },
            .field => |index| return self.moveFocus(index),
            .card => return .none,
        }
    }

    fn editField(self: *State, key: KeyInput) Effect {
        const field = &self.fields[self.focus];
        const was_mismatch = self.mismatch;
        self.mismatch = false;
        const changed = if (key.symbol == symbols.backspace)
            field.deleteLast()
        else if (key.ctrl and key.symbol == symbols.letter_u)
            field.clear()
        else if (key.ctrl or key.alt or key.text.len == 0)
            false
        else
            field.append(key.text);
        return if (changed or was_mismatch) .redraw else .none;
    }

    fn moveFocus(self: *State, index: usize) Effect {
        if (index >= self.kind.fieldCount() or index == self.focus) return .none;
        self.focus = index;
        return .redraw;
    }

    // Return or the OK button: submit when there is something to send.
    fn tryOk(self: *State) Effect {
        switch (self.kind) {
            .yes_no => return .submit,
            .password => return if (self.fields[0].len > 0) .submit else .none,
            .new_password => return self.tryNewPassword(),
        }
    }

    fn tryNewPassword(self: *State) Effect {
        if (self.fields[0].len == 0) return .none;
        if (self.fields[1].len == 0) return self.moveFocus(1);
        if (!std.mem.eql(u8, self.fields[0].slice(), self.fields[1].slice())) {
            self.wipe();
            self.mismatch = true;
            return .redraw;
        }
        return .submit;
    }
};

const testing = std.testing;

fn typeText(state: *State, text: []const u8) void {
    _ = state.handleKey(.{ .symbol = 'x', .text = text });
}

test "typing, backspace and Ctrl+U edit the focused field" {
    var state = State{};
    typeText(&state, "abc");
    try testing.expectEqual(Effect.redraw, state.handleKey(.{ .symbol = symbols.backspace }));
    try testing.expectEqualStrings("ab", state.secret());
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = 'v', .text = "v", .ctrl = true }));
    try testing.expectEqual(Effect.redraw, state.handleKey(.{ .symbol = symbols.letter_u, .ctrl = true }));
    try testing.expectEqual(@as(usize, 0), state.secret().len);
}

test "Return submits only a typed password, Escape and the backdrop cancel" {
    var state = State{};
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = symbols.return_key }));
    typeText(&state, "pw");
    try testing.expectEqual(Effect.submit, state.handleKey(.{ .symbol = symbols.return_key }));
    try testing.expectEqual(Effect.cancel, state.handleKey(.{ .symbol = symbols.escape }));
    try testing.expectEqual(Effect.cancel, state.handleHit(.outside));
    try testing.expectEqual(Effect.cancel, state.handleHit(.cancel));
    try testing.expectEqual(Effect.submit, state.handleHit(.ok));
}

test "a yes or no question takes Return as yes and types nothing" {
    var state = State{};
    state.begin(.yes_no, false);
    typeText(&state, "abc");
    try testing.expectEqual(@as(usize, 0), state.secret().len);
    try testing.expectEqual(Effect.submit, state.handleKey(.{ .symbol = symbols.return_key }));
}

test "a new password needs the same text twice" {
    var state = State{};
    state.begin(.new_password, false);
    typeText(&state, "one");
    try testing.expectEqual(Effect.redraw, state.handleKey(.{ .symbol = symbols.return_key }));
    try testing.expectEqual(@as(usize, 1), state.focus);
    typeText(&state, "two");
    try testing.expectEqual(Effect.redraw, state.handleKey(.{ .symbol = symbols.return_key }));
    try testing.expect(state.mismatch);
    try testing.expectEqual(@as(usize, 0), state.fields[0].len);
    typeText(&state, "same");
    _ = state.handleKey(.{ .symbol = tab_key });
    typeText(&state, "same");
    try testing.expectEqual(Effect.submit, state.handleKey(.{ .symbol = symbols.return_key }));
}

test "the checkbox toggles and a new prompt wipes the field" {
    var state = State{};
    typeText(&state, "secret");
    try testing.expectEqual(Effect.redraw, state.handleHit(.choice));
    try testing.expect(state.choice);
    state.begin(.password, false);
    try testing.expect(!state.choice);
    for (state.fields[0].bytes) |byte| try testing.expectEqual(@as(u8, 0), byte);
}
