// SPDX-License-Identifier: GPL-3.0-or-later
//! The session lock of `ext-session-lock-v1`: while it holds, the compositor
//! shows only our lock surfaces and sends input only to them. If the shell
//! dies while locked, the compositor keeps the screen locked, so the only way
//! out is `unlockAndDestroy`, which the lock screen calls after a correct
//! password.

const std = @import("std");
const c = @import("wayland_c");
const Connection = @import("connection.zig").Connection;

/// What the compositor said about the lock.
pub const LockEvent = enum {
    /// The screen is locked: only lock surfaces are shown.
    locked,
    /// The compositor refused the lock or ended it; the lock is dead.
    finished,
};

/// One session lock. Lives on the heap because its listener keeps a pointer
/// to it.
pub const SessionLock = struct {
    allocator: std.mem.Allocator,
    lock: *c.struct_ext_session_lock_v1,
    is_locked: bool = false,
    is_finished: bool = false,
    /// Events not yet taken by `takeEvent`, oldest first.
    news_locked: bool = false,
    news_finished: bool = false,

    /// Asks the compositor to lock the session. The answer (`locked` or
    /// `finished`) arrives as an event; see `takeEvent`. The caller frees the
    /// result with `unlockAndDestroy` or `release`.
    pub fn create(allocator: std.mem.Allocator, connection: *const Connection) !*SessionLock {
        const manager = connection.sessionLockManagerProxy() orelse return error.SessionLockUnsupported;
        const self = try allocator.create(SessionLock);
        errdefer allocator.destroy(self);
        const lock = c.ext_session_lock_manager_v1_lock(manager) orelse return error.OutOfMemory;
        self.* = .{ .allocator = allocator, .lock = lock };
        if (c.ext_session_lock_v1_add_listener(lock, &lock_listener, self) != 0) {
            c.ext_session_lock_v1_destroy(lock);
            return error.SessionLockListenerFailed;
        }
        return self;
    }

    /// The oldest event not yet taken, or null.
    pub fn takeEvent(self: *SessionLock) ?LockEvent {
        if (self.news_locked) {
            self.news_locked = false;
            return .locked;
        }
        if (self.news_finished) {
            self.news_finished = false;
            return .finished;
        }
        return null;
    }

    /// True while the compositor holds the screen locked for us.
    pub fn isLocked(self: *const SessionLock) bool {
        return self.is_locked and !self.is_finished;
    }

    /// Ends the lock and frees it. Only for a correct password: this is
    /// what lets the user back in.
    pub fn unlockAndDestroy(self: *SessionLock) void {
        if (self.isLocked()) {
            c.ext_session_lock_v1_unlock_and_destroy(self.lock);
        } else {
            c.ext_session_lock_v1_destroy(self.lock);
        }
        self.allocator.destroy(self);
    }

    /// Frees the lock without unlocking. While locked only our side is
    /// forgotten: no request goes out, so the screen stays locked (asking to
    /// destroy a held lock is a protocol error, which would also keep it
    /// locked, but loudly).
    pub fn release(self: *SessionLock) void {
        if (self.isLocked()) {
            c.wl_proxy_destroy(@ptrCast(self.lock));
        } else {
            c.ext_session_lock_v1_destroy(self.lock);
        }
        self.allocator.destroy(self);
    }

    /// For the wrapper files in this folder only, as it returns a C pointer.
    pub fn proxy(self: *const SessionLock) *c.struct_ext_session_lock_v1 {
        return self.lock;
    }
};

// libwayland keeps a pointer to this, so it must outlive every lock.
const lock_listener: c.struct_ext_session_lock_v1_listener = .{
    .locked = handleLocked,
    .finished = handleFinished,
};

fn handleLocked(data: ?*anyopaque, _: ?*c.struct_ext_session_lock_v1) callconv(.c) void {
    const self: *SessionLock = @ptrCast(@alignCast(data.?));
    self.is_locked = true;
    self.news_locked = true;
}

fn handleFinished(data: ?*anyopaque, _: ?*c.struct_ext_session_lock_v1) callconv(.c) void {
    const self: *SessionLock = @ptrCast(@alignCast(data.?));
    self.is_finished = true;
    self.news_finished = true;
}

test "events are taken once, locked before finished" {
    var lock = SessionLock{ .allocator = std.testing.allocator, .lock = undefined };
    handleLocked(&lock, null);
    handleFinished(&lock, null);
    try std.testing.expect(!lock.isLocked());
    try std.testing.expectEqual(@as(?LockEvent, .locked), lock.takeEvent());
    try std.testing.expectEqual(@as(?LockEvent, .finished), lock.takeEvent());
    try std.testing.expectEqual(@as(?LockEvent, null), lock.takeEvent());
}

// Locking needs a compositor; the headless rig checks it.
test {
    std.testing.refAllDecls(SessionLock);
}
