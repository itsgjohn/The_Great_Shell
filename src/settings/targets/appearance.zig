// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the simple keys of `[theme]` and `[animation]` live in a `Config`; see `catalog_targets.zig`.

const std = @import("std");
const schema = @import("../../config/schema.zig");
const catalog_targets = @import("../catalog_targets.zig");

const Config = schema.Config;
const choiceSetter = catalog_targets.choiceSetter;

fn themeSourceField(config: *Config) *schema.ThemeSource {
    return &config.theme.source;
}

/// `[theme] source`.
pub const themeSource = choiceSetter(schema.ThemeSource, themeSourceField);

/// `[theme] colors_file`.
pub fn themeColorsFile(config: *Config) *schema.Path {
    return &config.theme.colors_file;
}

/// `[theme] icon_font`.
pub fn themeIconFont(config: *Config) *schema.Name {
    return &config.theme.icon_font;
}

/// `[animation] enabled`.
pub fn animationEnabled(config: *Config) *bool {
    return &config.animation.enabled;
}

/// `[animation] duration_scale`.
pub fn animationDurationScale(config: *Config) *f32 {
    return &config.animation.duration_scale;
}

test "an accessor reaches its own field" {
    var config = Config{};
    const before = config.animation.enabled;
    animationEnabled(&config).* = !before;
    try std.testing.expectEqual(!before, config.animation.enabled);
}
