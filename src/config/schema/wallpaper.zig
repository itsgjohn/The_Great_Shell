// SPDX-License-Identifier: GPL-3.0-or-later
//! The `[wallpaper]` section: an opt-in picture drawn on each output's
//! background layer. Off by default; then nothing is decoded, drawn or run.

const std = @import("std");
const common = @import("common.zig");

const Path = common.Path;

/// How a picture is fitted to an output.
pub const WallpaperFill = enum {
    /// Scaled to cover the output, keeping its shape; the overflow is cut.
    cover,
    /// Scaled to fit inside the output, keeping its shape; the rest shows
    /// the `surface` colour.
    contain,
    /// Drawn at its own size in the middle.
    center,
    /// Repeated at its own size from the top left corner.
    tile,
    /// Scaled to the output's exact size, ignoring its shape.
    stretch,
};

/// Which colour scheme matugen makes from the picture.
pub const MatugenMode = enum { dark, light };

/// The wallpaper.
pub const Wallpaper = struct {
    enabled: bool = false,
    /// The picture shown on every output until `wallpaper set` chooses one.
    /// Empty draws only the `surface` colour.
    path: Path = .{},
    fill: WallpaperFill = .cover,
    /// Make the theme colours from the picture with matugen.
    retheme: bool = false,
    matugen_mode: MatugenMode = .dark,
};

test "the wallpaper is off and fills by covering by default" {
    const wallpaper = Wallpaper{};
    try std.testing.expect(!wallpaper.enabled);
    try std.testing.expectEqual(@as(usize, 0), wallpaper.path.slice().len);
    try std.testing.expectEqual(WallpaperFill.cover, wallpaper.fill);
    try std.testing.expect(!wallpaper.retheme);
    try std.testing.expectEqual(MatugenMode.dark, wallpaper.matugen_mode);
}
