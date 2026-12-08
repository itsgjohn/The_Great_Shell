// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the simple keys of `[controls]` live in a `Config`; see `catalog_targets.zig`.

const std = @import("std");
const schema = @import("../../config/schema.zig");
const catalog_targets = @import("../catalog_targets.zig");

const Config = schema.Config;
const choiceSetter = catalog_targets.choiceSetter;

/// `[controls] enabled`.
pub fn controlsEnabled(config: *Config) *bool {
    return &config.controls.enabled;
}

fn controlsEdgeField(config: *Config) *schema.ControlsEdge {
    return &config.controls.edge;
}

/// `[controls] edge`.
pub const controlsEdge = choiceSetter(schema.ControlsEdge, controlsEdgeField);

/// `[controls] width`.
pub fn controlsWidth(config: *Config) *u32 {
    return &config.controls.width;
}

/// `[controls] settings_command`.
pub fn controlsSettingsCommand(config: *Config) *schema.Path {
    return &config.controls.settings_command;
}

test "an accessor reaches its own field" {
    var config = Config{};
    const before = config.controls.enabled;
    controlsEnabled(&config).* = !before;
    try std.testing.expectEqual(!before, config.controls.enabled);
}
