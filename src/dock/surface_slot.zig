// SPDX-License-Identifier: GPL-3.0-or-later
//! One of the dock's layer surfaces with its two buffers: made when shown,
//! destroyed when hidden. The dock, its trigger strip, the tooltip and the
//! menu each use one.

const std = @import("std");
const Connection = @import("../wayland/connection.zig").Connection;
const layer_surface = @import("../wayland/layer_surface.zig");
const LayerSurface = layer_surface.LayerSurface;
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const ShmBuffer = @import("../wayland/shm_buffer.zig").ShmBuffer;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const Canvas = @import("../draw/canvas.zig").Canvas;
const Size = @import("dock_layout.zig").Size;

/// The dock appears on the first output.
const output_index = 0;

/// A shown surface. Free with `close`.
pub const SurfaceSlot = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
    /// The size last asked for.
    wanted: Size,

    /// Makes the surface; it draws once the compositor configures it.
    pub fn open(allocator: std.mem.Allocator, connection: *const Connection, options: layer_surface.Options) !SurfaceSlot {
        const surface = try LayerSurface.create(allocator, connection, output_index, options);
        return .{
            .surface = surface,
            .buffers = BufferPair.init(allocator, connection, .translucent),
            .wanted = .{ .width = options.width, .height = options.height },
        };
    }

    /// Removes the surface and frees its buffers.
    pub fn close(self: *SurfaceSlot) void {
        // The surface goes first, so the buffers are no longer shown when freed.
        self.surface.destroy();
        self.buffers.deinit();
    }

    /// The id pointer events use for it.
    pub fn id(self: *const SurfaceSlot) SurfaceId {
        return self.surface.id();
    }

    /// Asks for `size` when it differs from the last request.
    pub fn resize(self: *SurfaceSlot, size: Size) void {
        if (std.meta.eql(self.wanted, size)) return;
        self.wanted = size;
        self.surface.requestSize(size.width, size.height);
    }

    /// A buffer to draw a new frame into, or null when there is nothing to
    /// do: not configured yet, no reason to draw (`dirty`, a configure or a
    /// due frame), or both buffers busy.
    pub fn bufferToDraw(self: *SurfaceSlot, dirty: bool) !?*ShmBuffer {
        const surface = self.surface;
        if (!surface.needs_draw and !dirty and !surface.frameReady()) return null;
        const size = surface.size() orelse return null;
        if (size.width == 0 or size.height == 0) return null;
        return try self.buffers.acquire(size.width, size.height);
    }
};

// Creating a surface needs a compositor; the headless check covers it.
test {
    std.testing.refAllDecls(SurfaceSlot);
}
