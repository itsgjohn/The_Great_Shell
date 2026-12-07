// SPDX-License-Identifier: GPL-3.0-or-later
//! The keymap the compositor sends, wrapped around xkbcommon: it turns key
//! codes into key symbols and text, and tracks the modifiers. Only
//! `keyboard.zig` uses it.

const std = @import("std");
const c = @import("wayland_c");

/// Wayland key codes are Linux input codes; xkb numbers keys 8 higher, as X
/// did.
const xkb_keycode_offset = 8;

/// Longest text one key press produces; a few UTF-8 characters at most.
pub const key_text_capacity = 16;

/// The modifier keys the shell reacts to.
pub const Modifiers = packed struct {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    super: bool = false,
    /// Caps Lock is on, so the lock screen can warn about it.
    caps_lock: bool = false,
};

/// Text typed by one key, kept inline so events need no allocation.
pub const KeyText = struct {
    bytes: [key_text_capacity]u8 = undefined,
    len: usize = 0,

    /// The text as a slice; empty for keys that type nothing.
    pub fn slice(self: *const KeyText) []const u8 {
        return self.bytes[0..self.len];
    }
};

/// One compiled keymap and its modifier state.
pub const Keymap = struct {
    context: *c.struct_xkb_context,
    keymap: *c.struct_xkb_keymap,
    state: *c.struct_xkb_state,

    /// Compiles the keymap text the compositor shared through `fd`, which
    /// holds `size` bytes. The caller still owns `fd` and frees the result
    /// with `deinit`.
    pub fn fromFd(fd: std.posix.fd_t, size: usize) !Keymap {
        if (size == 0) return error.EmptyKeymap;
        // Version 7 seats share the memory read-only, so it must be mapped
        // private.
        const mapping = try std.posix.mmap(null, size, .{ .READ = true }, .{ .TYPE = .PRIVATE }, fd, 0);
        defer std.posix.munmap(mapping);
        return fromText(mapping);
    }

    /// Compiles keymap text, which may end in a zero byte as Wayland sends
    /// it. The caller frees the result with `deinit`.
    pub fn fromText(text: []const u8) !Keymap {
        const context = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS) orelse return error.XkbContextFailed;
        errdefer c.xkb_context_unref(context);
        const length = std.mem.indexOfScalar(u8, text, 0) orelse text.len;
        const keymap = c.xkb_keymap_new_from_buffer(
            context,
            text.ptr,
            length,
            c.XKB_KEYMAP_FORMAT_TEXT_V1,
            c.XKB_KEYMAP_COMPILE_NO_FLAGS,
        ) orelse return error.KeymapInvalid;
        errdefer c.xkb_keymap_unref(keymap);
        const state = c.xkb_state_new(keymap) orelse return error.OutOfMemory;
        return .{ .context = context, .keymap = keymap, .state = state };
    }

    /// Frees the state, keymap and context.
    pub fn deinit(self: *Keymap) void {
        c.xkb_state_unref(self.state);
        c.xkb_keymap_unref(self.keymap);
        c.xkb_context_unref(self.context);
    }

    /// Applies the modifier masks from the compositor's `modifiers` event.
    pub fn updateModifiers(self: *Keymap, depressed: u32, latched: u32, locked: u32, group: u32) void {
        _ = c.xkb_state_update_mask(self.state, depressed, latched, locked, 0, 0, group);
    }

    /// Returns which modifiers are held or locked right now.
    pub fn modifiers(self: *const Keymap) Modifiers {
        return .{
            .shift = self.isActive(c.XKB_MOD_NAME_SHIFT),
            .ctrl = self.isActive(c.XKB_MOD_NAME_CTRL),
            .alt = self.isActive(c.XKB_MOD_NAME_ALT),
            .super = self.isActive(c.XKB_MOD_NAME_LOGO),
            .caps_lock = self.isActive(c.XKB_MOD_NAME_CAPS),
        };
    }

    /// Returns the key symbol (an `XKB_KEY_*` value) of Linux key `code`
    /// with the current modifiers, or 0 when it has none.
    pub fn keySymbol(self: *const Keymap, code: u32) u32 {
        return c.xkb_state_key_get_one_sym(self.state, code + xkb_keycode_offset);
    }

    /// Returns the text Linux key `code` types with the current modifiers.
    /// Control characters (from Ctrl+letter, Enter, Escape) count as no text.
    pub fn keyText(self: *const Keymap, code: u32) KeyText {
        var text: KeyText = .{};
        // The size includes room for the zero byte xkb writes at the end.
        const written = c.xkb_state_key_get_utf8(self.state, code + xkb_keycode_offset, &text.bytes, text.bytes.len);
        if (written <= 0 or written >= text.bytes.len) return .{};
        text.len = @intCast(written);
        if (!isPrintable(text.slice())) return .{};
        return text;
    }

    /// Returns whether holding Linux key `code` should repeat it. Modifier
    /// keys, for example, do not.
    pub fn keyRepeats(self: *const Keymap, code: u32) bool {
        return c.xkb_keymap_key_repeats(self.keymap, code + xkb_keycode_offset) != 0;
    }

    fn isActive(self: *const Keymap, name: [*:0]const u8) bool {
        return c.xkb_state_mod_name_is_active(self.state, name, c.XKB_STATE_MODS_EFFECTIVE) > 0;
    }
};

/// Returns whether `text` holds no ASCII control characters, so it can be
/// typed into a field. UTF-8 bytes above 0x7f are always printable here.
pub fn isPrintable(text: []const u8) bool {
    const first_printable = 0x20;
    const delete = 0x7f;
    for (text) |byte| {
        if (byte < first_printable or byte == delete) return false;
    }
    return true;
}

test "letters and UTF-8 are printable" {
    try std.testing.expect(isPrintable("a"));
    try std.testing.expect(isPrintable("é"));
    try std.testing.expect(isPrintable(" "));
}

test "control characters are not printable" {
    try std.testing.expect(!isPrintable("\r"));
    try std.testing.expect(!isPrintable("\x1b"));
    try std.testing.expect(!isPrintable("\x15"));
    try std.testing.expect(!isPrintable("\x7f"));
}

// A real keymap from the system's xkb rules, so key codes and modifiers can be
// checked without a compositor.
fn testKeymap() !Keymap {
    const context = c.xkb_context_new(c.XKB_CONTEXT_NO_FLAGS) orelse return error.XkbContextFailed;
    errdefer c.xkb_context_unref(context);
    const names: c.struct_xkb_rule_names = .{ .rules = null, .model = null, .layout = "us", .variant = null, .options = null };
    const keymap = c.xkb_keymap_new_from_names(context, &names, c.XKB_KEYMAP_COMPILE_NO_FLAGS) orelse
        return error.SkipZigTest;
    errdefer c.xkb_keymap_unref(keymap);
    const state = c.xkb_state_new(keymap) orelse return error.OutOfMemory;
    return .{ .context = context, .keymap = keymap, .state = state };
}

/// Linux input codes used by the tests.
const key_a = 30;
const key_left_shift = 42;

test "a key types its letter and repeats" {
    var keymap = try testKeymap();
    defer keymap.deinit();
    const text = keymap.keyText(key_a);
    try std.testing.expectEqualStrings("a", text.slice());
    try std.testing.expectEqual(@as(u32, c.XKB_KEY_a), keymap.keySymbol(key_a));
    try std.testing.expect(keymap.keyRepeats(key_a));
    try std.testing.expect(!keymap.keyRepeats(key_left_shift));
}

test "shift and ctrl change the text" {
    var keymap = try testKeymap();
    defer keymap.deinit();
    const shift_mask = @as(u32, 1) << @intCast(c.xkb_keymap_mod_get_index(keymap.keymap, c.XKB_MOD_NAME_SHIFT));
    keymap.updateModifiers(shift_mask, 0, 0, 0);
    try std.testing.expectEqualStrings("A", keymap.keyText(key_a).slice());
    try std.testing.expect(keymap.modifiers().shift);

    const ctrl_mask = @as(u32, 1) << @intCast(c.xkb_keymap_mod_get_index(keymap.keymap, c.XKB_MOD_NAME_CTRL));
    keymap.updateModifiers(ctrl_mask, 0, 0, 0);
    try std.testing.expect(keymap.modifiers().ctrl);
    try std.testing.expectEqualStrings("", keymap.keyText(key_a).slice());
}
