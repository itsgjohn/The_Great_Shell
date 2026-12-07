// SPDX-License-Identifier: GPL-3.0-or-later
//! The keyboard of the seat, turned into plain Zig key events with symbols,
//! text and modifiers (through `xkb.zig`). It exists only while a surface that
//! wants keys is open: the owner creates it then and destroys it on close.
//! Held keys repeat through a timerfd that the keyboard borrows from its
//! creator (the overlay set keeps the one timer); the event loop polls it
//! and then calls `handleRepeatTimer`.

const std = @import("std");
const linux = std.os.linux;
const c = @import("wayland_c");
const event_queue = @import("event_queue.zig");
const xkb = @import("xkb.zig");
const key_repeat = @import("key_repeat.zig");
const pointer_module = @import("pointer.zig");
const Connection = @import("connection.zig").Connection;

pub const SurfaceId = pointer_module.SurfaceId;
pub const Modifiers = xkb.Modifiers;
pub const KeyText = xkb.KeyText;

/// What the keyboard did.
pub const KeyEvent = union(enum) {
    /// Keys now go to this surface.
    enter: SurfaceId,
    /// Keys no longer go to this surface.
    leave: SurfaceId,
    key: Key,

    /// One key went down, repeated while held, or came up.
    pub const Key = struct {
        /// The `XKB_KEY_*` symbol, for keys such as Escape, Return or Up.
        symbol: u32,
        /// What the key types; empty for keys that type nothing.
        text: KeyText,
        modifiers: Modifiers,
        state: State,
    };

    pub const State = enum { pressed, repeated, released };
};

/// Key events kept between two drains; far more than a person types between
/// two turns of the loop.
pub const queue_capacity = 64;

/// Fixed-size first-in first-out queue of key events.
pub const EventQueue = event_queue.EventQueue(KeyEvent, queue_capacity);

/// The seat's keyboard while it is open. Lives on the heap because the
/// listeners keep a pointer to it.
pub const Keyboard = struct {
    allocator: std.mem.Allocator,
    /// The seat's owner, which tells this keyboard when the seat gains or
    /// loses its keyboard.
    seat_owner: *pointer_module.Pointer,
    keyboard: ?*c.struct_wl_keyboard = null,
    /// Null until the compositor sends a keymap; keys are ignored until then.
    keymap: ?xkb.Keymap = null,
    /// Borrowed from the creator, which outlives this keyboard; only one
    /// keyboard is open at a time, so one timer serves them all.
    repeat: *key_repeat.KeyRepeat,
    queue: EventQueue = .{},
    focus: ?SurfaceId = null,

    /// Starts taking keys from the seat of `connection`, repeating held
    /// keys with `repeat` (null when the timer could not be opened, which
    /// fails). A seat without a keyboard yet (a headless compositor) is
    /// fine: the keyboard binds when one appears. Only one keyboard may be
    /// open at a time. The caller frees the result with `destroy`, before
    /// closing `connection` or `repeat`.
    pub fn create(allocator: std.mem.Allocator, connection: *const Connection, repeat: ?*key_repeat.KeyRepeat) !*Keyboard {
        const seat_owner = connection.seatOwner() orelse return error.NoSeat;
        if (seat_owner.keyboard != null) return error.KeyboardAlreadyOpen;
        const timer = repeat orelse return error.NoKeyRepeat;

        const self = try allocator.create(Keyboard);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .seat_owner = seat_owner, .repeat = timer };

        seat_owner.keyboard = self;
        self.seatChanged(seat_owner.hasKeyboard());
        return self;
    }

    /// Releases the keyboard and its keymap, stops the borrowed timer (so
    /// the next keyboard does not repeat this one's key) and frees the struct.
    pub fn destroy(self: *Keyboard) void {
        self.seat_owner.keyboard = null;
        self.releaseKeyboard();
        self.allocator.destroy(self);
    }

    /// Returns the oldest event not yet handled, or null.
    pub fn nextEvent(self: *Keyboard) ?KeyEvent {
        return self.queue.pop();
    }

    /// Returns the surface keys go to, or null.
    pub fn focusedSurface(self: *const Keyboard) ?SurfaceId {
        return self.focus;
    }

    /// Queues the repeats of the held key that are due.
    pub fn handleRepeatTimer(self: *Keyboard) void {
        const count = self.repeat.takeRepeats();
        const code = self.repeat.held_code orelse return;
        for (0..count) |_| self.queueKey(code, .repeated);
    }

    /// Called by the seat's owner when the seat gains or loses its keyboard.
    pub fn seatChanged(self: *Keyboard, has_keyboard: bool) void {
        if (has_keyboard) {
            self.bindKeyboard();
        } else {
            self.releaseKeyboard();
        }
    }

    fn bindKeyboard(self: *Keyboard) void {
        if (self.keyboard != null) return;
        const keyboard = c.wl_seat_get_keyboard(self.seat_owner.seat) orelse return;
        if (c.wl_keyboard_add_listener(keyboard, &keyboard_listener, self) != 0) {
            c.wl_keyboard_destroy(keyboard);
            return;
        }
        self.keyboard = keyboard;
        std.log.debug("wayland: keyboard bound", .{});
    }

    fn releaseKeyboard(self: *Keyboard) void {
        self.stopRepeat();
        if (self.focus) |surface| self.queue.push(.{ .leave = surface });
        self.focus = null;
        if (self.keymap) |*keymap| keymap.deinit();
        self.keymap = null;
        const keyboard = self.keyboard orelse return;
        self.keyboard = null;
        // Older seats have no request for giving the keyboard back.
        if (c.wl_keyboard_get_version(keyboard) >= c.WL_KEYBOARD_RELEASE_SINCE_VERSION) {
            c.wl_keyboard_release(keyboard);
        } else {
            c.wl_keyboard_destroy(keyboard);
        }
    }

    fn setKeymap(self: *Keyboard, fd: std.posix.fd_t, size: usize) void {
        const keymap = xkb.Keymap.fromFd(fd, size) catch |err| {
            std.log.warn("wayland: keymap not usable: {s}", .{@errorName(err)});
            return;
        };
        if (self.keymap) |*old| old.deinit();
        self.keymap = keymap;
    }

    fn handleKey(self: *Keyboard, code: u32, pressed: bool) void {
        if (self.keymap == null) return;
        if (!pressed) {
            self.queueKey(code, .released);
            self.repeat.release(code) catch |err| logRepeatError(err);
            return;
        }
        self.queueKey(code, .pressed);
        if (!self.keymap.?.keyRepeats(code)) return;
        self.repeat.start(code) catch |err| logRepeatError(err);
    }

    fn queueKey(self: *Keyboard, code: u32, state: KeyEvent.State) void {
        const keymap = if (self.keymap) |*current| current else return;
        self.queue.push(.{ .key = .{
            .symbol = keymap.keySymbol(code),
            .text = keymap.keyText(code),
            .modifiers = keymap.modifiers(),
            .state = state,
        } });
    }

    fn stopRepeat(self: *Keyboard) void {
        self.repeat.stop() catch |err| logRepeatError(err);
    }
};

// Listeners cannot return errors, so a broken timer is logged where it is
// noticed; typing still works, only without repeat.
fn logRepeatError(err: anyerror) void {
    std.log.warn("wayland: key repeat timer failed: {s}", .{@errorName(err)});
}

fn surfaceId(surface: ?*c.struct_wl_surface) SurfaceId {
    return @fromBackingInt(@intCast(@intFromPtr(surface)));
}

// libwayland keeps a pointer to this, so it must outlive every keyboard.
const keyboard_listener: c.struct_wl_keyboard_listener = .{
    .keymap = handleKeymap,
    .enter = handleEnter,
    .leave = handleLeave,
    .key = handleKey,
    .modifiers = handleModifiers,
    .repeat_info = handleRepeatInfo,
};

fn keyboardFrom(data: ?*anyopaque) *Keyboard {
    return @ptrCast(@alignCast(data.?));
}

fn handleKeymap(data: ?*anyopaque, _: ?*c.struct_wl_keyboard, format: u32, fd: i32, size: u32) callconv(.c) void {
    // The descriptor is ours to close whatever the format.
    defer _ = linux.close(fd);
    if (format != c.WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) return;
    keyboardFrom(data).setKeymap(fd, size);
}

// Keys already held when focus arrives are ignored, so a key that opened the
// surface does not also type into it.
fn handleEnter(
    data: ?*anyopaque,
    _: ?*c.struct_wl_keyboard,
    _: u32,
    surface: ?*c.struct_wl_surface,
    _: [*c]c.struct_wl_array,
) callconv(.c) void {
    const self = keyboardFrom(data);
    self.focus = surfaceId(surface);
    self.queue.push(.{ .enter = surfaceId(surface) });
}

fn handleLeave(data: ?*anyopaque, _: ?*c.struct_wl_keyboard, _: u32, surface: ?*c.struct_wl_surface) callconv(.c) void {
    const self = keyboardFrom(data);
    self.stopRepeat();
    // A leave for a surface that has no focus (already reported when the seat
    // lost its keyboard) is not news.
    if (self.focus != surfaceId(surface)) return;
    self.focus = null;
    self.queue.push(.{ .leave = surfaceId(surface) });
}

fn handleKey(data: ?*anyopaque, _: ?*c.struct_wl_keyboard, _: u32, _: u32, code: u32, state: u32) callconv(.c) void {
    keyboardFrom(data).handleKey(code, state == c.WL_KEYBOARD_KEY_STATE_PRESSED);
}

fn handleModifiers(
    data: ?*anyopaque,
    _: ?*c.struct_wl_keyboard,
    _: u32,
    depressed: u32,
    latched: u32,
    locked: u32,
    group: u32,
) callconv(.c) void {
    const self = keyboardFrom(data);
    const keymap = if (self.keymap) |*current| current else return;
    keymap.updateModifiers(depressed, latched, locked, group);
}

fn handleRepeatInfo(data: ?*anyopaque, _: ?*c.struct_wl_keyboard, rate: i32, delay: i32) callconv(.c) void {
    keyboardFrom(data).repeat.settings = .{ .rate = rate, .delay_ms = delay };
}

test {
    _ = xkb;
    _ = key_repeat;
    _ = event_queue;
}

test "the key queue keeps events in order" {
    var queue: EventQueue = .{};
    const first: SurfaceId = @fromBackingInt(1);
    const second: SurfaceId = @fromBackingInt(2);
    queue.push(.{ .enter = first });
    queue.push(.{ .leave = second });
    try std.testing.expectEqual(first, queue.pop().?.enter);
    try std.testing.expectEqual(second, queue.pop().?.leave);
    try std.testing.expectEqual(null, queue.pop());
}

// Binding needs a compositor, so this only makes sure the code compiles; the
// key probe checks it headless.
test {
    std.testing.refAllDecls(Keyboard);
}
