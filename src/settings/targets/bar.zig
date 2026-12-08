// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the simple keys of `[bar]`, `[clock]` and `[tray]` live in a `Config`; see `catalog_targets.zig`.

const std = @import("std");
const schema = @import("../../config/schema.zig");
const catalog_targets = @import("../catalog_targets.zig");

const Config = schema.Config;
const choiceSetter = catalog_targets.choiceSetter;

/// `[bar] enabled`.
pub fn barEnabled(config: *Config) *bool {
    return &config.bar.enabled;
}

fn barPositionField(config: *Config) *schema.BarPosition {
    return &config.bar.position;
}

/// `[bar] position`.
pub const barPosition = choiceSetter(schema.BarPosition, barPositionField);

/// `[bar] height`.
pub fn barHeight(config: *Config) *u32 {
    return &config.bar.height;
}

/// `[bar] label_icon`.
pub fn barLabelIcon(config: *Config) *schema.Name {
    return &config.bar.label_icon;
}

/// `[bar] popouts`.
pub fn barPopouts(config: *Config) *bool {
    return &config.bar.popouts;
}

/// `[clock] seconds`.
pub fn clockSeconds(config: *Config) *bool {
    return &config.clock.seconds;
}

/// `[tray] icon_theme`.
pub fn trayIconTheme(config: *Config) *schema.Name {
    return &config.tray.icon_theme;
}

test "an accessor reaches its own field" {
    var config = Config{};
    const before = config.bar.enabled;
    barEnabled(&config).* = !before;
    try std.testing.expectEqual(!before, config.bar.enabled);
}
