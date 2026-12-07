// SPDX-License-Identifier: GPL-3.0-or-later
//! Two shm buffers for one surface, so the shell can draw the next frame while
//! the compositor still reads the last one.

const std = @import("std");
const Connection = @import("connection.zig").Connection;
const shm_buffer = @import("shm_buffer.zig");
const ShmBuffer = shm_buffer.ShmBuffer;

/// Number of buffers per surface.
const buffer_count = 2;

/// The two buffers of one surface. Created lazily by `acquire`.
pub const BufferPair = struct {
    allocator: std.mem.Allocator,
    connection: *const Connection,
    format: shm_buffer.PixelFormat,
    buffers: [buffer_count]?*ShmBuffer = @splat(null),

    /// Makes an empty pair whose buffers use `format`. The caller calls
    /// `deinit` after the surface that shows the buffers is gone, and before
    /// closing `connection`.
    pub fn init(allocator: std.mem.Allocator, connection: *const Connection, format: shm_buffer.PixelFormat) BufferPair {
        return .{ .allocator = allocator, .connection = connection, .format = format };
    }

    /// Frees both buffers.
    pub fn deinit(self: *BufferPair) void {
        for (&self.buffers) |*slot| {
            if (slot.*) |buffer| buffer.destroy();
            slot.* = null;
        }
    }

    /// Returns a buffer of `width` * `height` pixels that the compositor is not
    /// reading, or null when both are busy (try again after a release event).
    /// The pair owns the buffer. Buffers of another size are replaced.
    pub fn acquire(self: *BufferPair, width: u32, height: u32) !?*ShmBuffer {
        self.dropWrongSize(width, height);
        for (self.buffers) |slot| {
            const buffer = slot orelse continue;
            if (!buffer.busy) return buffer;
        }
        for (&self.buffers) |*slot| {
            if (slot.* != null) continue;
            slot.* = try ShmBuffer.create(self.allocator, self.connection, width, height, self.format);
            return slot.*;
        }
        return null;
    }

    // The protocol lets a buffer be destroyed while the compositor still shows
    // it, so a busy buffer of the old size can go at once.
    fn dropWrongSize(self: *BufferPair, width: u32, height: u32) void {
        for (&self.buffers) |*slot| {
            const buffer = slot.* orelse continue;
            if (buffer.width == width and buffer.height == height) continue;
            buffer.destroy();
            slot.* = null;
        }
    }
};

// Creating buffers needs a compositor, so this only makes sure that the code
// compiles; the headless rig checks that it works.
test {
    std.testing.refAllDecls(BufferPair);
}
