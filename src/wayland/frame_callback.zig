// SPDX-License-Identifier: GPL-3.0-or-later
//! A `wl_surface.frame` request: the compositor answers it with `done` when
//! it is a good time to draw the next frame. Animations ask for one per
//! frame only while something moves, so a still shell never wakes up for
//! frames. The answer is a flag the owner reads on its next update.

const std = @import("std");
const c = @import("wayland_c");

/// At most one outstanding frame request of one surface. Must stay at a
/// fixed address while a request is pending, as the listener points at it.
pub const FrameCallback = struct {
    callback: ?*c.struct_wl_callback = null,
    /// Set when the compositor said "draw now"; cleared by the owner.
    ready: bool = false,

    /// Asks for a `done` after the next commit of `surface`. Does nothing
    /// when a request is already pending, as its answer comes anyway.
    pub fn request(self: *FrameCallback, surface: *c.struct_wl_surface) !void {
        if (self.callback != null) return;
        const callback = c.wl_surface_frame(surface) orelse return error.OutOfMemory;
        if (c.wl_callback_add_listener(callback, &callback_listener, self) != 0) {
            c.wl_callback_destroy(callback);
            return error.FrameListenerFailed;
        }
        self.callback = callback;
    }

    /// Drops a pending request, for a surface about to be destroyed.
    pub fn cancel(self: *FrameCallback) void {
        if (self.callback) |callback| c.wl_callback_destroy(callback);
        self.callback = null;
        self.ready = false;
    }
};

// libwayland keeps a pointer to this, so it must outlive every request.
const callback_listener: c.struct_wl_callback_listener = .{ .done = handleDone };

fn handleDone(data: ?*anyopaque, callback: ?*c.struct_wl_callback, _: u32) callconv(.c) void {
    const self: *FrameCallback = @ptrCast(@alignCast(data.?));
    // A callback fires once; the next frame needs a new request.
    c.wl_callback_destroy(callback);
    self.callback = null;
    self.ready = true;
}

// A frame request needs a compositor, so this only makes sure that the code
// compiles; the animation check shows that it works.
test {
    std.testing.refAllDecls(FrameCallback);
}
