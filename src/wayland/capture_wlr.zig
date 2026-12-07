// SPDX-License-Identifier: GPL-3.0-or-later
//! One output capture over `wlr-screencopy-unstable-v1`, the fallback for
//! compositors without the ext capture protocols. The frame names the
//! buffers it accepts, then copies into one. Used by `screen_capture.zig`
//! only. This protocol does not report the output's rotation, so a rotated
//! output comes out as the compositor stored it.

const std = @import("std");
const c = @import("wayland_c");
const Connection = @import("connection.zig").Connection;
const globals = @import("globals.zig");
const screen_capture = @import("screen_capture.zig");
const capture_pixels = @import("capture_pixels.zig");

const Queue = screen_capture.Queue;
const CaptureBuffer = screen_capture.CaptureBuffer;
const Picture = capture_pixels.Picture;

/// No cursor in the picture (the request's `overlay_cursor` argument).
const without_cursor = 0;
/// From this version the frame lists every buffer type, then `buffer_done`.
const buffer_done_version = 3;

/// One buffer the frame accepts in shared memory.
const BufferOffer = struct { format_code: u32, width: u32, height: u32, stride: u32 };

/// What the frame said so far.
const FrameState = struct {
    /// The best readable shm buffer offered.
    offer: ?BufferOffer = null,
    /// Set by `buffer_done`, or by the first `buffer` before version 3.
    offers_complete: bool = false,
    /// Before version 3 the list has no end marker.
    lists_end: bool,
    y_invert: bool = false,
    /// True once the frame is `ready` or `failed`.
    finished: bool = false,
    failed: bool = false,

    fn offerBuffer(self: *FrameState, offer: BufferOffer) void {
        if (!self.lists_end) self.offers_complete = true;
        const rank = capture_pixels.formatPreference(offer.format_code);
        if (rank == 0) return;
        if (self.offer) |current| {
            if (capture_pixels.formatPreference(current.format_code) >= rank) return;
        }
        self.offer = offer;
    }

    fn fail(self: *FrameState) void {
        self.failed = true;
        self.finished = true;
        // A failure can come before the offers end; stop waiting for them.
        self.offers_complete = true;
    }
};

/// Copies `output` into a new picture over wlr-screencopy, waiting on
/// `queue`. The caller owns the result.
pub fn capture(allocator: std.mem.Allocator, connection: *const Connection, queue: *Queue, output: *c.struct_wl_output) !Picture {
    const global = connection.screencopy orelse return error.CaptureUnsupported;
    const version = globals.bindVersion(global.version, globals.screencopy_manager_version);
    const manager: *c.struct_zwlr_screencopy_manager_v1 = @ptrCast(
        try queue.bind(connection, global.name, &c.zwlr_screencopy_manager_v1_interface, version),
    );
    defer c.zwlr_screencopy_manager_v1_destroy(manager);

    const frame = c.zwlr_screencopy_manager_v1_capture_output(manager, without_cursor, output) orelse return error.OutOfMemory;
    defer c.zwlr_screencopy_frame_v1_destroy(frame);
    var state = FrameState{ .lists_end = version >= buffer_done_version };
    if (c.zwlr_screencopy_frame_v1_add_listener(frame, &frame_listener, &state) != 0) return error.ListenerFailed;

    try queue.waitUntil(&state.offers_complete);
    if (state.failed) return error.CaptureFailed;
    const offer = state.offer orelse return error.NoReadableFormat;
    var buffer = try CaptureBuffer.create(connection, offer.width, offer.height, offer.stride, offer.format_code);
    defer buffer.destroy();
    c.zwlr_screencopy_frame_v1_copy(frame, buffer.proxy);
    try queue.waitUntil(&state.finished);
    if (state.failed) return error.CaptureFailed;
    return buffer.toPicture(allocator, .normal, state.y_invert);
}

// libwayland keeps a pointer to this, so it must outlive every capture.
const frame_listener: c.struct_zwlr_screencopy_frame_v1_listener = .{
    .buffer = handleBuffer,
    .flags = handleFlags,
    .ready = handleReady,
    .failed = handleFailed,
    .damage = handleDamage,
    .linux_dmabuf = handleLinuxDmabuf,
    .buffer_done = handleBufferDone,
};

fn frameState(data: ?*anyopaque) *FrameState {
    return @ptrCast(@alignCast(data.?));
}

fn handleBuffer(data: ?*anyopaque, _: ?*c.struct_zwlr_screencopy_frame_v1, format: u32, width: u32, height: u32, stride: u32) callconv(.c) void {
    frameState(data).offerBuffer(.{ .format_code = format, .width = width, .height = height, .stride = stride });
}

fn handleFlags(data: ?*anyopaque, _: ?*c.struct_zwlr_screencopy_frame_v1, flags: u32) callconv(.c) void {
    frameState(data).y_invert = flags & c.ZWLR_SCREENCOPY_FRAME_V1_FLAGS_Y_INVERT != 0;
}

fn handleReady(data: ?*anyopaque, _: ?*c.struct_zwlr_screencopy_frame_v1, _: u32, _: u32, _: u32) callconv(.c) void {
    frameState(data).finished = true;
}

fn handleFailed(data: ?*anyopaque, _: ?*c.struct_zwlr_screencopy_frame_v1) callconv(.c) void {
    frameState(data).fail();
}

// The whole frame is read, so which parts changed does not matter.
fn handleDamage(_: ?*anyopaque, _: ?*c.struct_zwlr_screencopy_frame_v1, _: u32, _: u32, _: u32, _: u32) callconv(.c) void {}

// GPU buffers are not used: shared memory is simpler and fast enough here.
fn handleLinuxDmabuf(_: ?*anyopaque, _: ?*c.struct_zwlr_screencopy_frame_v1, _: u32, _: u32, _: u32) callconv(.c) void {}

fn handleBufferDone(data: ?*anyopaque, _: ?*c.struct_zwlr_screencopy_frame_v1) callconv(.c) void {
    frameState(data).offers_complete = true;
}

test "the frame keeps the best readable buffer offered" {
    var state = FrameState{ .lists_end = true };
    state.offerBuffer(.{ .format_code = capture_pixels.shm_xbgr8888, .width = 4, .height = 2, .stride = 16 });
    state.offerBuffer(.{ .format_code = 0x30335258, .width = 4, .height = 2, .stride = 16 });
    try std.testing.expectEqual(capture_pixels.shm_xbgr8888, state.offer.?.format_code);
    try std.testing.expect(!state.offers_complete);
    state.offerBuffer(.{ .format_code = capture_pixels.shm_xrgb8888, .width = 4, .height = 2, .stride = 16 });
    try std.testing.expectEqual(capture_pixels.shm_xrgb8888, state.offer.?.format_code);
}

test "before version 3 the first buffer completes the offers" {
    var state = FrameState{ .lists_end = false };
    state.offerBuffer(.{ .format_code = capture_pixels.shm_argb8888, .width = 1, .height = 1, .stride = 4 });
    try std.testing.expect(state.offers_complete);
}
