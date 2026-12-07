// SPDX-License-Identifier: GPL-3.0-or-later
//! Which Wayland globals the shell uses and which version of each it binds.
//! Plain Zig with no C, so these rules can be tested without a compositor.

const std = @import("std");

/// The newest version of each global that the shell is written for.
pub const compositor_version = 4;
/// See `compositor_version`.
pub const shm_version = 1;
/// See `compositor_version`.
pub const output_version = 4;
/// See `compositor_version`.
pub const layer_shell_version = 4;
/// See `compositor_version`. Version 5 adds only scroll events, which the
/// shell ignores, and later versions are not needed.
pub const seat_version = 5;
/// See `compositor_version`. The lock screen's session lock manager.
pub const session_lock_manager_version = 1;
/// See `compositor_version`. The clipboard's data-control manager (ext).
pub const ext_data_control_manager_version = 1;
/// See `compositor_version`. The wlr data-control manager; version 2 adds
/// only the primary selection, which the clipboard ignores.
pub const wlr_data_control_manager_version = 1;

/// See `compositor_version`. The idle inhibit manager, bound for the control
/// centre's toggle.
pub const idle_inhibit_manager_version = 1;

/// See `compositor_version`. The foreign toplevel manager, bound only while
/// the dock is on; version 3 adds the `parent` event, which the dock ignores.
pub const foreign_toplevel_manager_version = 3;

/// See `compositor_version`. The screenshot tool's capture managers (ext),
/// bound only for the length of one capture.
pub const output_capture_source_manager_version = 1;
/// See `output_capture_source_manager_version`.
pub const image_copy_capture_manager_version = 1;
/// See `compositor_version`. The screenshot tool's fallback (wlr); version 3
/// lists every buffer type and ends the list with `buffer_done`.
pub const screencopy_manager_version = 3;

/// A global that the shell binds, or for the data-control managers, notes
/// so the clipboard can bind it later, only when it is turned on.
pub const GlobalKind = enum {
    compositor,
    shm,
    output,
    layer_shell,
    seat,
    session_lock_manager,
    ext_data_control_manager,
    wlr_data_control_manager,
    idle_inhibit_manager,
    foreign_toplevel_manager,
    output_capture_source_manager,
    image_copy_capture_manager,
    screencopy_manager,
};

/// Returns the kind of global behind `name`, or null if the shell ignores it.
pub fn kindForInterface(name: []const u8) ?GlobalKind {
    if (std.mem.eql(u8, name, "wl_compositor")) return .compositor;
    if (std.mem.eql(u8, name, "wl_shm")) return .shm;
    if (std.mem.eql(u8, name, "wl_output")) return .output;
    if (std.mem.eql(u8, name, "zwlr_layer_shell_v1")) return .layer_shell;
    if (std.mem.eql(u8, name, "wl_seat")) return .seat;
    if (std.mem.eql(u8, name, "ext_session_lock_manager_v1")) return .session_lock_manager;
    if (std.mem.eql(u8, name, "ext_data_control_manager_v1")) return .ext_data_control_manager;
    if (std.mem.eql(u8, name, "zwlr_data_control_manager_v1")) return .wlr_data_control_manager;
    if (std.mem.eql(u8, name, "zwp_idle_inhibit_manager_v1")) return .idle_inhibit_manager;
    if (std.mem.eql(u8, name, "zwlr_foreign_toplevel_manager_v1")) return .foreign_toplevel_manager;
    if (std.mem.eql(u8, name, "ext_output_image_capture_source_manager_v1")) return .output_capture_source_manager;
    if (std.mem.eql(u8, name, "ext_image_copy_capture_manager_v1")) return .image_copy_capture_manager;
    if (std.mem.eql(u8, name, "zwlr_screencopy_manager_v1")) return .screencopy_manager;
    return null;
}

/// Returns the version to bind. Asking for more than the compositor offers is
/// a protocol error, and so is receiving events newer than the shell knows.
pub fn bindVersion(advertised: u32, supported: u32) u32 {
    return @min(advertised, supported);
}

test "the globals the shell needs are recognised" {
    try std.testing.expectEqual(GlobalKind.compositor, kindForInterface("wl_compositor"));
    try std.testing.expectEqual(GlobalKind.shm, kindForInterface("wl_shm"));
    try std.testing.expectEqual(GlobalKind.output, kindForInterface("wl_output"));
    try std.testing.expectEqual(GlobalKind.layer_shell, kindForInterface("zwlr_layer_shell_v1"));
}

test "the foreign toplevel manager is recognised" {
    try std.testing.expectEqual(GlobalKind.foreign_toplevel_manager, kindForInterface("zwlr_foreign_toplevel_manager_v1"));
}

test "the capture managers are recognised" {
    try std.testing.expectEqual(GlobalKind.output_capture_source_manager, kindForInterface("ext_output_image_capture_source_manager_v1"));
    try std.testing.expectEqual(GlobalKind.image_copy_capture_manager, kindForInterface("ext_image_copy_capture_manager_v1"));
    try std.testing.expectEqual(GlobalKind.screencopy_manager, kindForInterface("zwlr_screencopy_manager_v1"));
}

test "the seat is recognised" {
    try std.testing.expectEqual(GlobalKind.seat, kindForInterface("wl_seat"));
}

test "the session lock manager is recognised" {
    try std.testing.expectEqual(GlobalKind.session_lock_manager, kindForInterface("ext_session_lock_manager_v1"));
}

test "both data-control managers are recognised" {
    try std.testing.expectEqual(GlobalKind.ext_data_control_manager, kindForInterface("ext_data_control_manager_v1"));
    try std.testing.expectEqual(GlobalKind.wlr_data_control_manager, kindForInterface("zwlr_data_control_manager_v1"));
}

test "the idle inhibit manager is recognised" {
    try std.testing.expectEqual(GlobalKind.idle_inhibit_manager, kindForInterface("zwp_idle_inhibit_manager_v1"));
}

test "other globals are ignored" {
    try std.testing.expectEqual(null, kindForInterface("wl_data_device_manager"));
    try std.testing.expectEqual(null, kindForInterface("wl_compositor_extra"));
    try std.testing.expectEqual(null, kindForInterface(""));
}

test "the bound version is the older of the two" {
    try std.testing.expectEqual(3, bindVersion(3, 4));
    try std.testing.expectEqual(4, bindVersion(6, 4));
    try std.testing.expectEqual(4, bindVersion(4, 4));
}
