// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the simple keys of `[wallpaper]` live in a `Config`; see `catalog_targets.zig`.

const std = @import("std");
const schema = @import("../../config/schema.zig");
const catalog_targets = @import("../catalog_targets.zig");

const Config = schema.Config;
const choiceSetter = catalog_targets.choiceSetter;

/// `[wallpaper] enabled`.
pub fn wallpaperEnabled(config: *Config) *bool {
    return &config.wallpaper.enabled;
}

/// `[wallpaper] path`.
pub fn wallpaperPath(config: *Config) *schema.Path {
    return &config.wallpaper.path;
}

fn wallpaperFillField(config: *Config) *schema.WallpaperFill {
    return &config.wallpaper.fill;
}

/// `[wallpaper] fill`.
pub const wallpaperFill = choiceSetter(schema.WallpaperFill, wallpaperFillField);

/// `[wallpaper] retheme`.
pub fn wallpaperRetheme(config: *Config) *bool {
    return &config.wallpaper.retheme;
}

fn wallpaperMatugenModeField(config: *Config) *schema.MatugenMode {
    return &config.wallpaper.matugen_mode;
}

/// `[wallpaper] matugen_mode`.
pub const wallpaperMatugenMode = choiceSetter(schema.MatugenMode, wallpaperMatugenModeField);

test "an accessor reaches its own field" {
    var config = Config{};
    const before = config.wallpaper.enabled;
    wallpaperEnabled(&config).* = !before;
    try std.testing.expectEqual(!before, config.wallpaper.enabled);
}
