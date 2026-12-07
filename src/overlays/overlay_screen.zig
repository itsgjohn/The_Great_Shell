// SPDX-License-Identifier: GPL-3.0-or-later
//! What every overlay needs to make, size and fill its surfaces. The bar
//! set lends one to the overlay set for each show, so a source hands over
//! only a view and never a Wayland handle.

const std = @import("std");
const schema = @import("../config/schema.zig");
const Font = @import("../text/font.zig").Font;
const FontLibrary = @import("../text/font_face.zig").FontLibrary;
const Connection = @import("../wayland/connection.zig").Connection;
const KeyRepeat = @import("../wayland/key_repeat.zig").KeyRepeat;

/// The shared things an overlay's `show` may use. Nothing here is owned:
/// the bar set keeps them alive while it lives.
pub const Screen = struct {
    /// Frees and allocates the overlay's surfaces and buffers.
    allocator: std.mem.Allocator,
    /// For overlays that read files (the wallpaper).
    io: std.Io,
    connection: *const Connection,
    /// The label font the bars draw with.
    font: *Font,
    /// Opens the extra fonts some overlays draw with.
    library: FontLibrary,
    animation: schema.Animation,
    /// The overlay set's one key-repeat timer, for the keyboard of a
    /// keyboard overlay; the set fills it in before each show.
    key_repeat: ?*KeyRepeat = null,
};
