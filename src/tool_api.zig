// SPDX-License-Identifier: GPL-3.0-or-later
//! The parts of the shell that the test tools in `tools/` may use, as the
//! module `shell`. A module can only import files below its root, so the
//! tools reach the Wayland wrapper through this file.

/// The connection to the compositor.
pub const Connection = @import("wayland/connection.zig").Connection;
/// Layer-shell surfaces and their options.
pub const layer_surface = @import("wayland/layer_surface.zig");
/// Shared-memory pixel buffers.
pub const shm_buffer = @import("wayland/shm_buffer.zig");
/// The seat's keyboard and its key events.
pub const keyboard = @import("wayland/keyboard.zig");
/// The timer that repeats a held key; a keyboard needs one.
pub const key_repeat = @import("wayland/key_repeat.zig");
/// Colours for filling a buffer.
pub const Rgb = @import("theme.zig").Rgb;
