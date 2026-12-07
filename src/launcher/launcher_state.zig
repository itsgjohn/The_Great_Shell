// SPDX-License-Identifier: GPL-3.0-or-later
//! What the launcher's search field holds and which result row is selected,
//! and what each key does to them. Pure: no Wayland and no files, so every
//! key rule is tested here.

const std = @import("std");

/// Longest search text kept, in bytes; typing past it is ignored.
pub const max_query_bytes = 128;

/// The `XKB_KEY_*` symbols the launcher reacts to.
pub const symbols = struct {
    pub const escape: u32 = 0xff1b;
    pub const return_key: u32 = 0xff0d;
    pub const keypad_enter: u32 = 0xff8d;
    pub const backspace: u32 = 0xff08;
    pub const up: u32 = 0xff52;
    pub const down: u32 = 0xff54;
    pub const letter_n: u32 = 'n';
    pub const letter_p: u32 = 'p';
    pub const letter_u: u32 = 'u';
};

/// One key press (or repeat), as the launcher needs it.
pub const KeyInput = struct {
    symbol: u32,
    /// What the key types; empty for keys that type nothing.
    text: []const u8 = "",
    ctrl: bool = false,
};

/// What a key led to, so the owner knows what to redo.
pub const Effect = enum {
    none,
    /// The search text changed: rank the results again.
    query_changed,
    /// Another row is selected: redraw.
    selection_moved,
    /// Run the selected row.
    activate,
    /// Close the launcher.
    close,
};

/// The search text and the selected row.
pub const State = struct {
    query_bytes: [max_query_bytes]u8 = undefined,
    query_len: usize = 0,
    /// Index of the selected row; 0 when there are none.
    selected: usize = 0,
    /// Rows the results now have, so the selection stays among them.
    row_count: usize = 0,

    /// The search text.
    pub fn query(self: *const State) []const u8 {
        return self.query_bytes[0..self.query_len];
    }

    /// Empties the search text and selects the first row.
    pub fn reset(self: *State) void {
        self.query_len = 0;
        self.selected = 0;
    }

    /// Tells the state how many rows the results have now; the selection
    /// moves back onto the last row if it was past it.
    pub fn setRowCount(self: *State, count: usize) void {
        self.row_count = count;
        if (count == 0) {
            self.selected = 0;
        } else if (self.selected >= count) {
            self.selected = count - 1;
        }
    }

    /// Selects row `index`. True when the selection changed.
    pub fn select(self: *State, index: usize) bool {
        if (index >= self.row_count or index == self.selected) return false;
        self.selected = index;
        return true;
    }

    /// Applies one key and says what it led to.
    pub fn handleKey(self: *State, key: KeyInput) Effect {
        switch (key.symbol) {
            symbols.escape => return .close,
            symbols.return_key, symbols.keypad_enter => return if (self.row_count > 0) .activate else .none,
            symbols.up => return self.move(.up),
            symbols.down => return self.move(.down),
            symbols.backspace => return self.removeLastCharacter(),
            else => {},
        }
        if (key.ctrl) return self.handleControlKey(key.symbol);
        return self.append(key.text);
    }

    // Ctrl+P and Ctrl+N move like the arrows (as in Emacs and shells);
    // Ctrl+U empties the field (as in a terminal).
    fn handleControlKey(self: *State, symbol: u32) Effect {
        switch (symbol) {
            symbols.letter_p => return self.move(.up),
            symbols.letter_n => return self.move(.down),
            symbols.letter_u => {
                if (self.query_len == 0) return .none;
                self.reset();
                return .query_changed;
            },
            else => return .none,
        }
    }

    const Direction = enum { up, down };

    // Stops at the first and last row instead of wrapping round.
    fn move(self: *State, direction: Direction) Effect {
        const wanted = switch (direction) {
            .up => if (self.selected == 0) return .none else self.selected - 1,
            .down => self.selected + 1,
        };
        return if (self.select(wanted)) .selection_moved else .none;
    }

    // Typed text that does not fit whole is dropped, so a character is
    // never cut in half.
    fn append(self: *State, text: []const u8) Effect {
        if (text.len == 0) return .none;
        if (self.query_len + text.len > max_query_bytes) return .none;
        @memcpy(self.query_bytes[self.query_len..][0..text.len], text);
        self.query_len += text.len;
        self.selected = 0;
        return .query_changed;
    }

    // Removes one whole UTF-8 character: its continuation bytes, then its
    // first byte.
    fn removeLastCharacter(self: *State) Effect {
        if (self.query_len == 0) return .none;
        var end = self.query_len - 1;
        while (end > 0 and isContinuationByte(self.query_bytes[end])) end -= 1;
        self.query_len = end;
        self.selected = 0;
        return .query_changed;
    }
};

fn isContinuationByte(byte: u8) bool {
    return byte & 0b1100_0000 == 0b1000_0000;
}

const testing = std.testing;

fn typeText(state: *State, text: []const u8) void {
    _ = state.handleKey(.{ .symbol = text[0], .text = text });
}

test "typing adds to the search text and selects the first row" {
    var state = State{};
    state.setRowCount(3);
    _ = state.select(2);
    typeText(&state, "f");
    try testing.expectEqual(Effect.query_changed, state.handleKey(.{ .symbol = 'i', .text = "i" }));
    try testing.expectEqualStrings("fi", state.query());
    try testing.expectEqual(@as(usize, 0), state.selected);
}

test "backspace removes a whole character" {
    var state = State{};
    typeText(&state, "a");
    typeText(&state, "\u{e9}");
    try testing.expectEqual(Effect.query_changed, state.handleKey(.{ .symbol = symbols.backspace }));
    try testing.expectEqualStrings("a", state.query());
    _ = state.handleKey(.{ .symbol = symbols.backspace });
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = symbols.backspace }));
}

test "ctrl+u empties the field and ctrl letters type nothing" {
    var state = State{};
    typeText(&state, "abc");
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = 'x', .text = "x", .ctrl = true }));
    try testing.expectEqual(Effect.query_changed, state.handleKey(.{ .symbol = symbols.letter_u, .ctrl = true }));
    try testing.expectEqualStrings("", state.query());
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = symbols.letter_u, .ctrl = true }));
}

test "arrows and ctrl+n/p move within the rows without wrapping" {
    var state = State{};
    state.setRowCount(2);
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = symbols.up }));
    try testing.expectEqual(Effect.selection_moved, state.handleKey(.{ .symbol = symbols.down }));
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = symbols.letter_n, .ctrl = true }));
    try testing.expectEqual(Effect.selection_moved, state.handleKey(.{ .symbol = symbols.letter_p, .ctrl = true }));
    try testing.expectEqual(@as(usize, 0), state.selected);
}

test "enter activates only when there is a row, escape always closes" {
    var state = State{};
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = symbols.return_key }));
    state.setRowCount(1);
    try testing.expectEqual(Effect.activate, state.handleKey(.{ .symbol = symbols.keypad_enter }));
    try testing.expectEqual(Effect.close, state.handleKey(.{ .symbol = symbols.escape }));
}

test "fewer rows pull the selection back" {
    var state = State{};
    state.setRowCount(5);
    _ = state.select(4);
    state.setRowCount(2);
    try testing.expectEqual(@as(usize, 1), state.selected);
    try testing.expect(!state.select(7));
}

test "text that does not fit is dropped whole" {
    var state = State{};
    const long: [max_query_bytes]u8 = @splat('a');
    try testing.expectEqual(Effect.query_changed, state.handleKey(.{ .symbol = 'a', .text = &long }));
    try testing.expectEqual(Effect.none, state.handleKey(.{ .symbol = 'b', .text = "b" }));
    try testing.expectEqual(max_query_bytes, state.query().len);
}
