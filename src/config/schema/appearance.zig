// SPDX-License-Identifier: GPL-3.0-or-later
//! The look of the shell as the config sets it: `[theme]` (colours and the
//! icon font) and `[animation]` (motion, off by default).

const std = @import("std");
const theme = @import("../../theme.zig");
const common = @import("common.zig");

const Name = common.Name;
const Path = common.Path;

/// Smallest and largest `[animation] duration_scale`, a duration multiplier.
pub const min_animation_duration_scale: f32 = 0.25;
pub const max_animation_duration_scale: f32 = 4;

/// Where the colours come from.
pub const ThemeSource = enum { static, matugen };

/// Motion. Off by default: then nothing animates and no frames are asked
/// for beyond what changes.
pub const Animation = struct {
    enabled: bool = false,
    /// Multiplies every animation's duration: 2 is twice as slow, 0.5
    /// twice as fast.
    duration_scale: f32 = 1.0,
};

/// Colours. `source` says whether they are fixed or generated.
pub const Theme = struct {
    source: ThemeSource = .static,
    /// One field per colour role; each is a `[theme]` key of the same name.
    palette: theme.Palette = .{},
    /// The roles `[theme]` set itself. They win over the generated file.
    pinned_roles: theme.RoleSet = .empty,
    /// Where the generated palette is read from when `source` is `matugen`;
    /// empty means the default under `$XDG_CACHE_HOME`.
    colors_file: Path = .{},
    /// The ligature icon font, as in the reference shell. Opened only when
    /// something draws an icon.
    icon_font: Name = Name.of("Material Symbols Rounded") catch unreachable,
};

test "the default theme matches the reference colours" {
    const defaults = Theme{};
    try std.testing.expectEqual(@as(u32, 0x17161d), defaults.palette.surface.toXrgb());
    try std.testing.expectEqual(@as(u32, 0xf5f3ff), defaults.palette.on_surface.toXrgb());
}
