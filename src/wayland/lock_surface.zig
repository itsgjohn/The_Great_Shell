// SPDX-License-Identifier: GPL-3.0-or-later
//! A lock surface of `ext-session-lock-v1`: the only thing the compositor
//! shows on one monitor while the session is locked. The compositor picks
//! its size (the whole monitor) and says so with a configure.

const std = @import("std");
const c = @import("wayland_c");
const Connection = @import("connection.zig").Connection;
const SessionLock = @import("session_lock.zig").SessionLock;
const ShmBuffer = @import("shm_buffer.zig").ShmBuffer;
const SurfaceId = @import("pointer.zig").SurfaceId;
const Size = @import("layer_surface.zig").Size;
const FrameCallback = @import("frame_callback.zig").FrameCallback;

/// One lock surface. Callers may read `needs_draw` and `output_name`; the
/// other fields belong to this file.
pub const LockSurface = struct {
    allocator: std.mem.Allocator,
    surface: ?*c.struct_wl_surface = null,
    lock_surface: ?*c.struct_ext_session_lock_surface_v1 = null,
    configured_size: ?Size = null,
    /// Set by each configure from the compositor, cleared by `present`.
    needs_draw: bool = false,
    /// The registry's number of the monitor it covers, to notice when that
    /// monitor goes away.
    output_name: u32,
    /// The frame request of the fade-in, if one is pending or answered.
    frame: FrameCallback = .{},

    /// Creates the lock surface of `lock` for the monitor at `output_index`.
    /// It cannot be drawn on until a configure arrived. The caller frees it
    /// with `destroy`, before the lock.
    pub fn create(
        allocator: std.mem.Allocator,
        connection: *const Connection,
        lock: *const SessionLock,
        output_index: usize,
    ) !*LockSurface {
        const output = try connection.outputProxy(output_index);
        // On the heap because the surface listener keeps a pointer to it.
        const self = try allocator.create(LockSurface);
        self.* = .{ .allocator = allocator, .output_name = connection.outputGlobalName(output_index).? };
        errdefer self.destroy();

        self.surface = c.wl_compositor_create_surface(connection.compositorProxy()) orelse
            return error.OutOfMemory;
        self.lock_surface = c.ext_session_lock_v1_get_lock_surface(lock.proxy(), self.surface, output) orelse
            return error.OutOfMemory;
        if (c.ext_session_lock_surface_v1_add_listener(self.lock_surface, &surface_listener, self) != 0) {
            return error.LockSurfaceListenerFailed;
        }
        return self;
    }

    /// Removes the surface and frees it.
    pub fn destroy(self: *LockSurface) void {
        self.frame.cancel();
        // The role object has to go before the surface it was given to.
        if (self.lock_surface) |lock_surface| c.ext_session_lock_surface_v1_destroy(lock_surface);
        if (self.surface) |surface| c.wl_surface_destroy(surface);
        self.allocator.destroy(self);
    }

    /// Returns the id that pointer and keyboard events use for this surface.
    pub fn id(self: *const LockSurface) SurfaceId {
        return @fromBackingInt(@intCast(@intFromPtr(self.surface)));
    }

    /// Returns the size from the latest configure, or null before the first.
    pub fn size(self: *const LockSurface) ?Size {
        return self.configured_size;
    }

    /// Asks the compositor to say when to draw the next frame; the answer
    /// sets `frameReady`. Call before `present`, whose commit sends it.
    pub fn requestFrame(self: *LockSurface) !void {
        try self.frame.request(self.surface.?);
    }

    /// True when a requested frame is due; `present` clears it.
    pub fn frameReady(self: *const LockSurface) bool {
        return self.frame.ready;
    }

    /// Shows `buffer`, which must have the configured size. Fails before the
    /// first configure, as the protocol forbids a buffer then.
    pub fn present(self: *LockSurface, buffer: *ShmBuffer) !void {
        if (self.configured_size == null) return error.SurfaceNotConfigured;
        c.wl_surface_attach(self.surface, buffer.proxy, 0, 0);
        c.wl_surface_damage_buffer(self.surface, 0, 0, @intCast(buffer.width), @intCast(buffer.height));
        c.wl_surface_commit(self.surface);
        buffer.busy = true;
        self.needs_draw = false;
        self.frame.ready = false;
    }
};

// libwayland keeps a pointer to this, so it must outlive every surface.
const surface_listener: c.struct_ext_session_lock_surface_v1_listener = .{
    .configure = handleConfigure,
};

fn handleConfigure(
    data: ?*anyopaque,
    lock_surface: ?*c.struct_ext_session_lock_surface_v1,
    serial: u32,
    width: u32,
    height: u32,
) callconv(.c) void {
    const self: *LockSurface = @ptrCast(@alignCast(data.?));
    c.ext_session_lock_surface_v1_ack_configure(lock_surface, serial);
    self.configured_size = .{ .width = width, .height = height };
    self.needs_draw = true;
}

// Creating a surface needs a compositor; the headless rig checks it.
test {
    std.testing.refAllDecls(LockSurface);
}
