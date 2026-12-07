// SPDX-License-Identifier: GPL-3.0-or-later
//! Keeps the screen from idling (no lock, no blanking) while on, through the
//! `idle-inhibit-unstable-v1` protocol. The protocol ties an inhibitor to a
//! visible surface, so while on the shell shows a 1x1 see-through layer
//! surface that nobody can click. Off, nothing exists. The state lives only
//! in memory: a restart of the shell lets the screen idle again.

const std = @import("std");
const c = @import("wayland_c");
const Connection = @import("connection.zig").Connection;
const LayerSurface = @import("layer_surface.zig").LayerSurface;
const BufferPair = @import("buffer_pair.zig").BufferPair;

/// Compositor rules can match the surface by this name.
const surface_namespace = "ryoku-idle-inhibit";
/// The surface appears on the first output.
const output_index = 0;
/// The surface is one pixel, the least the protocol can work with.
const surface_side = 1;
/// A zone of -1 never moves for, nor pushes, any other surface.
const ignore_other_zones = -1;
/// A fully see-through pixel.
const clear_pixel: u32 = 0;

const Active = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
    inhibitor: *c.struct_zwp_idle_inhibitor_v1,
};

/// The idle inhibitor. Make with `.{}`; free with `deinit` before closing
/// the connection.
pub const IdleInhibitor = struct {
    active: ?Active = null,
    /// Set once the missing protocol was logged, so a reload does not repeat it.
    logged_missing: bool = false,

    /// Removes the inhibitor and its surface.
    pub fn deinit(self: *IdleInhibitor) void {
        self.release();
    }

    /// True when the compositor offers the protocol. Logs the first time it
    /// does not, as the toggle then stays hidden.
    pub fn isAvailable(self: *IdleInhibitor, connection: *const Connection) bool {
        if (connection.idleInhibitManagerProxy() != null) return true;
        if (!self.logged_missing) std.log.info("controls: the compositor cannot inhibit idle, the toggle is hidden", .{});
        self.logged_missing = true;
        return false;
    }

    /// True while idling is inhibited.
    pub fn isOn(self: *const IdleInhibitor) bool {
        return self.active != null;
    }

    /// Turns the inhibit on or off. A failure is logged and leaves it off.
    pub fn set(self: *IdleInhibitor, allocator: std.mem.Allocator, connection: *const Connection, on: bool) void {
        if (on == self.isOn()) return;
        if (!on) return self.release();
        self.acquire(allocator, connection) catch |err| {
            std.log.warn("controls: cannot inhibit idle: {s}", .{@errorName(err)});
        };
    }

    /// Draws the surface's one pixel when the compositor asked, and lets go
    /// when the compositor closed the surface.
    pub fn update(self: *IdleInhibitor) !void {
        const active = if (self.active) |*open| open else return;
        if (active.surface.closed) return self.release();
        if (!active.surface.needs_draw) return;
        const size = active.surface.size() orelse return;
        const buffer = try active.buffers.acquire(size.width, size.height) orelse return;
        @memset(buffer.canvas().pixels, clear_pixel);
        try active.surface.present(buffer);
    }

    fn acquire(self: *IdleInhibitor, allocator: std.mem.Allocator, connection: *const Connection) !void {
        const manager = connection.idleInhibitManagerProxy() orelse return error.IdleInhibitUnsupported;
        if (connection.outputCount() == 0) return error.NoOutput;
        const surface = try LayerSurface.create(allocator, connection, output_index, .{
            .namespace = surface_namespace,
            .width = surface_side,
            .height = surface_side,
            .exclusive_zone = ignore_other_zones,
            .anchors = .{ .top = true, .left = true },
            .layer = .top,
            .click_through = true,
        });
        errdefer surface.destroy();
        const inhibitor = c.zwp_idle_inhibit_manager_v1_create_inhibitor(manager, surface.surface) orelse
            return error.OutOfMemory;
        self.active = .{
            .surface = surface,
            .buffers = BufferPair.init(allocator, connection, .translucent),
            .inhibitor = inhibitor,
        };
    }

    fn release(self: *IdleInhibitor) void {
        var active = self.active orelse return;
        c.zwp_idle_inhibitor_v1_destroy(active.inhibitor);
        // The surface goes first, so its buffers are no longer shown when freed.
        active.surface.destroy();
        active.buffers.deinit();
        self.active = null;
    }
};

// Creating surfaces needs a compositor; the control centre's headless check
// covers them.
test {
    std.testing.refAllDecls(IdleInhibitor);
}
