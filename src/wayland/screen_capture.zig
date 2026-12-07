// SPDX-License-Identifier: GPL-3.0-or-later
//! Copies what an output shows into memory, for the screenshot tool. Uses
//! `ext-image-copy-capture-v1` with `ext-image-capture-source-v1` when the
//! compositor offers them, else `wlr-screencopy-unstable-v1`. The managers
//! are bound for one capture and let go after it, so nothing stays bound
//! while the tool is idle or off.
//!
//! A capture runs on its own event queue and waits for the compositor with
//! a deadline, so it never runs the shell's other listeners meanwhile.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const c = @import("wayland_c");
const Connection = @import("connection.zig").Connection;
const shm_buffer = @import("shm_buffer.zig");
const capture_pixels = @import("capture_pixels.zig");
const capture_ext = @import("capture_ext.zig");
const capture_wlr = @import("capture_wlr.zig");
const monotonic = @import("../anim/monotonic.zig");

/// Upright XRGB8888 pixels of one output; free with `deinit`.
pub const Picture = capture_pixels.Picture;

/// Longest wait for the compositor during one capture. A healthy one
/// answers within a frame or two; this only stops a stuck one hanging the
/// shell, and stays under the IPC client's own wait of 2 s.
const capture_timeout_ms = 1500;

/// The capture protocol a compositor offers.
pub const Protocol = enum {
    ext,
    wlr,

    /// The protocol's name, for the log.
    pub fn name(self: Protocol) []const u8 {
        return switch (self) {
            .ext => "ext-image-copy-capture-v1",
            .wlr => "wlr-screencopy-unstable-v1",
        };
    }
};

/// The protocol `captureOutput` would use, or null when the compositor
/// offers none. The ext pair is preferred; it needs both of its managers.
pub fn availableProtocol(connection: *const Connection) ?Protocol {
    if (connection.output_capture_source != null and connection.image_copy_capture != null) return .ext;
    if (connection.screencopy != null) return .wlr;
    return null;
}

/// Copies what the output at `index` shows into a new picture. Blocks until
/// the compositor has copied it (or `capture_timeout_ms` passed). The caller
/// owns the result.
pub fn captureOutput(allocator: std.mem.Allocator, connection: *const Connection, index: usize) !Picture {
    const protocol = availableProtocol(connection) orelse return error.CaptureUnsupported;
    const output = try connection.outputProxy(index);
    var queue = try Queue.create(connection);
    // Every proxy of the capture is gone before the queue goes.
    defer queue.destroy();
    return switch (protocol) {
        .ext => capture_ext.capture(allocator, connection, &queue, output),
        .wlr => capture_wlr.capture(allocator, connection, &queue, output),
    };
}

/// A private event queue and the waiting on it. For the capture files only.
pub const Queue = struct {
    display: *c.struct_wl_display,
    queue: *c.struct_wl_event_queue,

    fn create(connection: *const Connection) !Queue {
        const display = connection.displayProxy();
        const queue = c.wl_display_create_queue(display) orelse return error.OutOfMemory;
        return .{ .display = display, .queue = queue };
    }

    fn destroy(self: *Queue) void {
        c.wl_event_queue_destroy(self.queue);
    }

    /// Binds the global `name` at `version` and moves it onto this queue, so
    /// every object made from it reports here too.
    pub fn bind(
        self: *Queue,
        connection: *const Connection,
        name: u32,
        interface: *const c.struct_wl_interface,
        version: u32,
    ) !*anyopaque {
        const proxy = c.wl_registry_bind(connection.registryProxy(), name, interface, version) orelse return error.OutOfMemory;
        c.wl_proxy_set_queue(@ptrCast(proxy), self.queue);
        return proxy;
    }

    /// Sends what is queued and runs this queue's listeners until `done`
    /// becomes true. Fails after `capture_timeout_ms`.
    pub fn waitUntil(self: *Queue, done: *const bool) !void {
        const deadline_ms = monotonic.nowMs() + capture_timeout_ms;
        while (true) {
            if (c.wl_display_dispatch_queue_pending(self.display, self.queue) < 0) return error.DispatchFailed;
            if (done.*) return;
            // Refused while events already wait on this queue: run them first.
            if (c.wl_display_prepare_read_queue(self.display, self.queue) != 0) continue;
            try self.readWithin(deadline_ms);
        }
    }

    // Completes a `prepare_read_queue` by reading, or by cancelling when
    // the deadline passed or the socket failed.
    fn readWithin(self: *Queue, deadline_ms: i64) !void {
        _ = c.wl_display_flush(self.display);
        const remaining_ms = deadline_ms - monotonic.nowMs();
        if (remaining_ms <= 0) {
            c.wl_display_cancel_read(self.display);
            return error.CaptureTimedOut;
        }
        var poll_fds = [_]posix.pollfd{.{ .fd = c.wl_display_get_fd(self.display), .events = posix.POLL.IN, .revents = 0 }};
        const ready = posix.poll(&poll_fds, @intCast(remaining_ms)) catch |err| {
            c.wl_display_cancel_read(self.display);
            return err;
        };
        if (ready == 0) {
            c.wl_display_cancel_read(self.display);
            return error.CaptureTimedOut;
        }
        if (c.wl_display_read_events(self.display) < 0) return error.DisplayReadFailed;
    }
};

/// Shared memory the compositor copies an output into. For the capture
/// files only.
pub const CaptureBuffer = struct {
    mapping: []align(std.heap.page_size_min) u8,
    proxy: *c.struct_wl_buffer,
    layout: capture_pixels.Layout,

    /// A buffer of `height` rows of `stride` bytes in the `wl_shm` format
    /// `format_code`, which must be one `capture_pixels` can read.
    pub fn create(connection: *const Connection, width: u32, height: u32, stride: u32, format_code: u32) !CaptureBuffer {
        const format = capture_pixels.formatFromShm(format_code) orelse return error.UnreadableFormat;
        if (width == 0 or height == 0) return error.EmptyCapture;
        if (stride < @as(u64, width) * capture_pixels.bytes_per_pixel) return error.BadStride;
        const size = std.math.cast(i32, @as(u64, stride) * height) orelse return error.BufferTooLarge;

        const memory_fd = try shm_buffer.createMemoryFile(@intCast(size));
        // The mapping and the pool keep the memory alive on their own.
        defer _ = linux.close(memory_fd);
        const mapping = try posix.mmap(null, @intCast(size), .{ .READ = true, .WRITE = true }, .{ .TYPE = .SHARED }, memory_fd, 0);
        errdefer posix.munmap(mapping);

        const pool = c.wl_shm_create_pool(connection.shmProxy(), memory_fd, size) orelse return error.OutOfMemory;
        defer c.wl_shm_pool_destroy(pool);
        const proxy = c.wl_shm_pool_create_buffer(pool, 0, @intCast(width), @intCast(height), @intCast(stride), format_code) orelse
            return error.OutOfMemory;
        return .{
            .mapping = mapping,
            .proxy = proxy,
            .layout = .{ .width = width, .height = height, .stride = stride, .format = format },
        };
    }

    /// Gives the buffer back and unmaps its memory.
    pub fn destroy(self: *CaptureBuffer) void {
        c.wl_buffer_destroy(self.proxy);
        posix.munmap(self.mapping);
    }

    /// The copied pixels, upright, with the capture's `transform` and
    /// `y_invert` applied. The caller owns the result.
    pub fn toPicture(self: *const CaptureBuffer, allocator: std.mem.Allocator, transform: capture_pixels.Transform, y_invert: bool) !Picture {
        var layout = self.layout;
        layout.transform = transform;
        layout.y_invert = y_invert;
        return capture_pixels.toUpright(allocator, self.mapping, layout);
    }
};

// Capturing needs a compositor; the headless rig checks it.
test {
    _ = capture_pixels;
    _ = capture_ext;
    _ = capture_wlr;
    std.testing.refAllDecls(Queue);
    std.testing.refAllDecls(CaptureBuffer);
}

test "the protocol names are the ones the log shows" {
    try std.testing.expectEqualStrings("ext-image-copy-capture-v1", Protocol.ext.name());
    try std.testing.expectEqualStrings("wlr-screencopy-unstable-v1", Protocol.wlr.name());
}
