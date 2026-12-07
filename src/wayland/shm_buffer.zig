// SPDX-License-Identifier: GPL-3.0-or-later
//! A drawable buffer in memory that the shell shares with the compositor
//! (`wl_shm`), so pixels reach the screen without being sent over the socket.

const std = @import("std");
const c = @import("wayland_c");
const canvas_module = @import("../draw/canvas.zig");
const Canvas = canvas_module.Canvas;
const Connection = @import("connection.zig").Connection;

/// Only shows up in `/proc`, to tell the shell's buffers apart when debugging.
const memory_file_name = "ryoku-shell-buffer";

/// How the compositor reads a buffer's pixels.
pub const PixelFormat = enum {
    /// XRGB8888: the top byte is ignored, every pixel is opaque.
    solid,
    /// ARGB8888 with premultiplied alpha: the top byte is how opaque a pixel
    /// is, so a card can have see-through rounded corners.
    translucent,
};

/// One XRGB8888 or ARGB8888 buffer. Its fields belong to the files in this
/// folder.
pub const ShmBuffer = struct {
    allocator: std.mem.Allocator,
    mapping: []align(std.heap.page_size_min) u8,
    proxy: *c.struct_wl_buffer,
    width: u32,
    height: u32,
    /// True from `present` until the compositor has finished reading the
    /// pixels. Drawing into a busy buffer can show half-drawn frames.
    busy: bool = false,

    /// Creates a buffer of `width` * `height` pixels in `format`. The caller
    /// frees it with `destroy`, before closing `connection`.
    pub fn create(
        allocator: std.mem.Allocator,
        connection: *const Connection,
        width: u32,
        height: u32,
        format: PixelFormat,
    ) !*ShmBuffer {
        const size = try canvas_module.bufferSize(width, height);

        // On the heap because the release listener keeps a pointer to it.
        const self = try allocator.create(ShmBuffer);
        errdefer allocator.destroy(self);

        // The mapping and the compositor each keep the memory alive on their
        // own, so the file descriptor is only needed inside this function.
        const memory_fd = try createMemoryFile(size);
        defer _ = std.os.linux.close(memory_fd);

        const mapping = try std.posix.mmap(
            null,
            size,
            .{ .READ = true, .WRITE = true },
            .{ .TYPE = .SHARED },
            memory_fd,
            0,
        );
        errdefer std.posix.munmap(mapping);

        const proxy = try createProxy(connection, memory_fd, width, height, format);
        errdefer c.wl_buffer_destroy(proxy);

        self.* = .{
            .allocator = allocator,
            .mapping = mapping,
            .proxy = proxy,
            .width = width,
            .height = height,
        };
        if (c.wl_buffer_add_listener(proxy, &buffer_listener, self) != 0) {
            return error.BufferListenerFailed;
        }
        return self;
    }

    /// Gives the buffer back to the compositor, unmaps its memory and frees it.
    pub fn destroy(self: *ShmBuffer) void {
        c.wl_buffer_destroy(self.proxy);
        std.posix.munmap(self.mapping);
        self.allocator.destroy(self);
    }

    /// Returns a canvas over the buffer's pixels, valid until `destroy`.
    pub fn canvas(self: *ShmBuffer) Canvas {
        return .{
            .pixels = std.mem.bytesAsSlice(u32, self.mapping),
            .width = self.width,
            .height = self.height,
        };
    }
};

/// Returns an anonymous file of `size` bytes that lives only in memory. The
/// caller closes it. The screenshot tool's capture buffers use it too.
pub fn createMemoryFile(size: usize) !std.posix.fd_t {
    // The protocol describes buffer sizes with signed 32-bit numbers.
    const length = std.math.cast(i32, size) orelse return error.BufferTooLarge;

    const memory_fd = try std.posix.memfd_create(memory_file_name, std.posix.MFD.CLOEXEC);
    errdefer _ = std.os.linux.close(memory_fd);

    const result = std.os.linux.ftruncate(memory_fd, length);
    if (std.os.linux.errno(result) != .SUCCESS) return error.ResizeMemoryFileFailed;
    return memory_fd;
}

// Describes the memory file to the compositor as one buffer. `createMemoryFile`
// has already checked that every size here fits in an `i32`.
fn createProxy(
    connection: *const Connection,
    memory_fd: std.posix.fd_t,
    width: u32,
    height: u32,
    format: PixelFormat,
) !*c.struct_wl_buffer {
    const row_bytes: i32 = @intCast(canvas_module.stride(width));
    const rows: i32 = @intCast(height);

    const pool = c.wl_shm_create_pool(connection.shmProxy(), memory_fd, row_bytes * rows) orelse
        return error.OutOfMemory;
    // The buffer keeps the pool's memory alive, and no second buffer is cut
    // from it.
    defer c.wl_shm_pool_destroy(pool);

    return c.wl_shm_pool_create_buffer(
        pool,
        0,
        @intCast(width),
        rows,
        row_bytes,
        formatValue(format),
    ) orelse error.OutOfMemory;
}

// Both formats are ones every compositor must support.
fn formatValue(format: PixelFormat) u32 {
    return switch (format) {
        .solid => c.WL_SHM_FORMAT_XRGB8888,
        .translucent => c.WL_SHM_FORMAT_ARGB8888,
    };
}

// libwayland keeps a pointer to this, so it must outlive every buffer.
const buffer_listener: c.struct_wl_buffer_listener = .{
    .release = handleRelease,
};

fn handleRelease(data: ?*anyopaque, _: ?*c.struct_wl_buffer) callconv(.c) void {
    const self: *ShmBuffer = @ptrCast(@alignCast(data.?));
    self.busy = false;
}

// Creating a buffer needs a compositor, so this only makes sure that the code
// compiles; the headless rig checks that it works.
test {
    std.testing.refAllDecls(ShmBuffer);
}
