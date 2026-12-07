// SPDX-License-Identifier: GPL-3.0-or-later
//! One output capture over `ext-image-copy-capture-v1`: a capture source for
//! the output, a session that names the buffer size and formats, then one
//! frame copied into shared memory. Used by `screen_capture.zig` only.

const std = @import("std");
const c = @import("wayland_c");
const Connection = @import("connection.zig").Connection;
const globals = @import("globals.zig");
const screen_capture = @import("screen_capture.zig");
const capture_pixels = @import("capture_pixels.zig");

const Queue = screen_capture.Queue;
const CaptureBuffer = screen_capture.CaptureBuffer;
const Picture = capture_pixels.Picture;

/// No cursor in the picture: the screenshot shows the screen, not the pointer.
const capture_options = 0;

/// What the session said about the buffers it accepts.
const SessionState = struct {
    width: u32 = 0,
    height: u32 = 0,
    /// The best readable `wl_shm` format offered so far.
    format_code: ?u32 = null,
    /// True once the constraints are complete (`done`) or the session ended.
    answered: bool = false,
    stopped: bool = false,

    fn offerFormat(self: *SessionState, code: u32) void {
        const rank = capture_pixels.formatPreference(code);
        if (rank == 0) return;
        if (self.format_code) |current| {
            if (capture_pixels.formatPreference(current) >= rank) return;
        }
        self.format_code = code;
    }
};

/// What the frame said while it was copied.
const FrameState = struct {
    transform: capture_pixels.Transform = .normal,
    /// True once the frame is `ready` or `failed`.
    finished: bool = false,
    failed: bool = false,
};

/// Copies `output` into a new picture over the ext protocols, waiting on
/// `queue`. The caller owns the result.
pub fn capture(allocator: std.mem.Allocator, connection: *const Connection, queue: *Queue, output: *c.struct_wl_output) !Picture {
    const source_global = connection.output_capture_source orelse return error.CaptureUnsupported;
    const copy_global = connection.image_copy_capture orelse return error.CaptureUnsupported;

    const source_version = globals.bindVersion(source_global.version, globals.output_capture_source_manager_version);
    const source_manager: *c.struct_ext_output_image_capture_source_manager_v1 = @ptrCast(
        try queue.bind(connection, source_global.name, &c.ext_output_image_capture_source_manager_v1_interface, source_version),
    );
    defer c.ext_output_image_capture_source_manager_v1_destroy(source_manager);
    const copy_version = globals.bindVersion(copy_global.version, globals.image_copy_capture_manager_version);
    const copy_manager: *c.struct_ext_image_copy_capture_manager_v1 = @ptrCast(
        try queue.bind(connection, copy_global.name, &c.ext_image_copy_capture_manager_v1_interface, copy_version),
    );
    defer c.ext_image_copy_capture_manager_v1_destroy(copy_manager);

    const source = c.ext_output_image_capture_source_manager_v1_create_source(source_manager, output) orelse return error.OutOfMemory;
    defer c.ext_image_capture_source_v1_destroy(source);
    const session = c.ext_image_copy_capture_manager_v1_create_session(copy_manager, source, capture_options) orelse return error.OutOfMemory;
    defer c.ext_image_copy_capture_session_v1_destroy(session);

    var session_state = SessionState{};
    if (c.ext_image_copy_capture_session_v1_add_listener(session, &session_listener, &session_state) != 0) return error.ListenerFailed;
    try queue.waitUntil(&session_state.answered);
    if (session_state.stopped) return error.CaptureStopped;
    const format_code = session_state.format_code orelse return error.NoReadableFormat;

    const width = session_state.width;
    var buffer = try CaptureBuffer.create(connection, width, session_state.height, width * capture_pixels.bytes_per_pixel, format_code);
    defer buffer.destroy();
    const frame_state = try copyFrame(queue, session, &buffer);
    return buffer.toPicture(allocator, frame_state.transform, false);
}

// Asks for one frame into `buffer` and waits until it is copied.
fn copyFrame(queue: *Queue, session: *c.struct_ext_image_copy_capture_session_v1, buffer: *CaptureBuffer) !FrameState {
    const frame = c.ext_image_copy_capture_session_v1_create_frame(session) orelse return error.OutOfMemory;
    defer c.ext_image_copy_capture_frame_v1_destroy(frame);
    var state = FrameState{};
    if (c.ext_image_copy_capture_frame_v1_add_listener(frame, &frame_listener, &state) != 0) return error.ListenerFailed;

    c.ext_image_copy_capture_frame_v1_attach_buffer(frame, buffer.proxy);
    // The whole buffer is new to the compositor, so all of it is damaged.
    c.ext_image_copy_capture_frame_v1_damage_buffer(frame, 0, 0, @intCast(buffer.layout.width), @intCast(buffer.layout.height));
    c.ext_image_copy_capture_frame_v1_capture(frame);
    try queue.waitUntil(&state.finished);
    if (state.failed) return error.CaptureFailed;
    return state;
}

// libwayland keeps pointers to these, so they must outlive every capture.
const session_listener: c.struct_ext_image_copy_capture_session_v1_listener = .{
    .buffer_size = handleBufferSize,
    .shm_format = handleShmFormat,
    .dmabuf_device = handleDmabufDevice,
    .dmabuf_format = handleDmabufFormat,
    .done = handleSessionDone,
    .stopped = handleSessionStopped,
};

const frame_listener: c.struct_ext_image_copy_capture_frame_v1_listener = .{
    .transform = handleTransform,
    .damage = handleDamage,
    .presentation_time = handlePresentationTime,
    .ready = handleReady,
    .failed = handleFailed,
};

fn sessionState(data: ?*anyopaque) *SessionState {
    return @ptrCast(@alignCast(data.?));
}

fn frameState(data: ?*anyopaque) *FrameState {
    return @ptrCast(@alignCast(data.?));
}

fn handleBufferSize(data: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_session_v1, width: u32, height: u32) callconv(.c) void {
    const state = sessionState(data);
    state.width = width;
    state.height = height;
}

fn handleShmFormat(data: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_session_v1, format: u32) callconv(.c) void {
    sessionState(data).offerFormat(format);
}

// GPU buffers are not used: shared memory is simpler and fast enough here.
fn handleDmabufDevice(_: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_session_v1, _: [*c]c.struct_wl_array) callconv(.c) void {}

fn handleDmabufFormat(_: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_session_v1, _: u32, _: [*c]c.struct_wl_array) callconv(.c) void {}

fn handleSessionDone(data: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_session_v1) callconv(.c) void {
    sessionState(data).answered = true;
}

fn handleSessionStopped(data: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_session_v1) callconv(.c) void {
    const state = sessionState(data);
    state.stopped = true;
    state.answered = true;
}

fn handleTransform(data: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_frame_v1, transform: u32) callconv(.c) void {
    frameState(data).transform = capture_pixels.Transform.fromValue(transform);
}

// The whole frame is read, so which parts changed does not matter.
fn handleDamage(_: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_frame_v1, _: i32, _: i32, _: i32, _: i32) callconv(.c) void {}

fn handlePresentationTime(_: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_frame_v1, _: u32, _: u32, _: u32) callconv(.c) void {}

fn handleReady(data: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_frame_v1) callconv(.c) void {
    frameState(data).finished = true;
}

fn handleFailed(data: ?*anyopaque, _: ?*c.struct_ext_image_copy_capture_frame_v1, _: u32) callconv(.c) void {
    const state = frameState(data);
    state.failed = true;
    state.finished = true;
}

test "the session keeps the best readable format it was offered" {
    var state = SessionState{};
    state.offerFormat(0x30335258);
    try std.testing.expectEqual(null, state.format_code);
    state.offerFormat(capture_pixels.shm_abgr8888);
    state.offerFormat(capture_pixels.shm_xrgb8888);
    state.offerFormat(capture_pixels.shm_argb8888);
    try std.testing.expectEqual(capture_pixels.shm_xrgb8888, state.format_code.?);
}
