// SPDX-License-Identifier: GPL-3.0-or-later
//! The libwayland listener for `wl_output`. Only the output name matters to
//! the shell; the other events need a handler anyway because they are sent.

const std = @import("std");
const c = @import("wayland_c");
const Connection = @import("connection.zig").Connection;

/// Listener to pass to `wl_output_add_listener` with the `Connection` as data.
/// libwayland keeps a pointer to it, so it must outlive every output.
pub const output_listener: c.struct_wl_output_listener = .{
    .geometry = handleOutputGeometry,
    .mode = handleOutputMode,
    .done = handleOutputDone,
    .scale = handleOutputScale,
    .name = handleOutputName,
    .description = handleOutputDescription,
};

fn handleOutputGeometry(
    _: ?*anyopaque,
    _: ?*c.struct_wl_output,
    _: i32,
    _: i32,
    _: i32,
    _: i32,
    _: i32,
    _: [*c]const u8,
    _: [*c]const u8,
    _: i32,
) callconv(.c) void {}

fn handleOutputMode(_: ?*anyopaque, _: ?*c.struct_wl_output, _: u32, _: i32, _: i32, _: i32) callconv(.c) void {}

fn handleOutputDone(_: ?*anyopaque, _: ?*c.struct_wl_output) callconv(.c) void {}

fn handleOutputScale(_: ?*anyopaque, _: ?*c.struct_wl_output, _: i32) callconv(.c) void {}

fn handleOutputDescription(_: ?*anyopaque, _: ?*c.struct_wl_output, _: [*c]const u8) callconv(.c) void {}

fn handleOutputName(data: ?*anyopaque, proxy: ?*c.struct_wl_output, label: [*c]const u8) callconv(.c) void {
    const self: *Connection = @ptrCast(@alignCast(data.?));
    self.setOutputName(proxy, std.mem.span(label));
}
