// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns a key press into what it means in the settings window, so the
//! window's logic reads in words (next, step left, activate, ...) instead
//! of `XKB_KEY_*` numbers.

const std = @import("std");

/// The `XKB_KEY_*` symbols the window reacts to.
pub const symbols = struct {
    pub const escape: u32 = 0xff1b;
    pub const return_key: u32 = 0xff0d;
    pub const keypad_enter: u32 = 0xff8d;
    pub const space: u32 = 0x0020;
    pub const tab: u32 = 0xff09;
    /// What Shift+Tab sends on most keymaps.
    pub const left_tab: u32 = 0xfe20;
    pub const backspace: u32 = 0xff08;
    pub const delete: u32 = 0xffff;
    pub const left: u32 = 0xff51;
    pub const up: u32 = 0xff52;
    pub const right: u32 = 0xff53;
    pub const down: u32 = 0xff54;
    pub const page_up: u32 = 0xff55;
    pub const page_down: u32 = 0xff56;
    pub const letter_u: u32 = 0x0075;
};

/// A key as the window sees it.
pub const Key = struct {
    symbol: u32,
    /// What the key types; empty for keys that type nothing.
    text: []const u8 = "",
    shift: bool = false,
    ctrl: bool = false,
};

/// What a key asks for.
pub const Command = union(enum) {
    close,
    up,
    down,
    next,
    previous,
    left,
    right,
    /// Enter: toggle, open or commit.
    activate,
    /// Space: like `activate`, except in a text field, where it types.
    space,
    delete,
    backspace,
    /// Ctrl+U: empty the text field.
    clear,
    /// Typed text.
    text: []const u8,
    none,
};

/// What `key` asks for.
pub fn commandOf(key: Key) Command {
    switch (key.symbol) {
        symbols.escape => return .close,
        symbols.up, symbols.page_up => return .up,
        symbols.down, symbols.page_down => return .down,
        symbols.tab => return if (key.shift) .previous else .next,
        symbols.left_tab => return .previous,
        symbols.left => return .left,
        symbols.right => return .right,
        symbols.return_key, symbols.keypad_enter => return .activate,
        symbols.delete => return .delete,
        symbols.backspace => return .backspace,
        else => {},
    }
    if (key.ctrl) return if (key.symbol == symbols.letter_u) .clear else .none;
    if (key.symbol == symbols.space) return .space;
    if (key.text.len > 0) return .{ .text = key.text };
    return .none;
}

/// True for keys worth repeating while held: movement, stepping and
/// deleting. Typed letters repeat too, as in any text field.
pub fn repeats(key: Key) bool {
    return switch (commandOf(key)) {
        .up, .down, .next, .previous, .left, .right, .backspace, .text => true,
        else => false,
    };
}

test "keys map to commands" {
    try std.testing.expectEqual(Command.close, commandOf(.{ .symbol = symbols.escape }));
    try std.testing.expectEqual(Command.previous, commandOf(.{ .symbol = symbols.tab, .shift = true }));
    try std.testing.expectEqual(Command.previous, commandOf(.{ .symbol = symbols.left_tab, .shift = true }));
    try std.testing.expectEqual(Command.next, commandOf(.{ .symbol = symbols.tab }));
    try std.testing.expectEqual(Command.clear, commandOf(.{ .symbol = symbols.letter_u, .text = "u", .ctrl = true }));
    try std.testing.expectEqual(Command.space, commandOf(.{ .symbol = symbols.space, .text = " " }));
    try std.testing.expectEqualStrings("a", commandOf(.{ .symbol = 0x61, .text = "a" }).text);
    try std.testing.expectEqual(Command.none, commandOf(.{ .symbol = 0xffe1 }));
    try std.testing.expect(repeats(.{ .symbol = symbols.down }));
    try std.testing.expect(!repeats(.{ .symbol = symbols.return_key }));
}
