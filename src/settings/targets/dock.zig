// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the simple keys of `[dock]` live in a `Config`; see `catalog_targets.zig`.

const std = @import("std");
const schema = @import("../../config/schema.zig");
const catalog_targets = @import("../catalog_targets.zig");

const Config = schema.Config;
const choiceSetter = catalog_targets.choiceSetter;

/// `[dock] enabled`.
pub fn dockEnabled(config: *Config) *bool {
    return &config.dock.enabled;
}

fn dockEdgeField(config: *Config) *schema.DockEdge {
    return &config.dock.edge;
}

/// `[dock] edge`.
pub const dockEdge = choiceSetter(schema.DockEdge, dockEdgeField);

/// `[dock] icon_size`.
pub fn dockIconSize(config: *Config) *u32 {
    return &config.dock.icon_size;
}

/// `[dock] reserve`.
pub fn dockReserve(config: *Config) *bool {
    return &config.dock.reserve;
}

/// `[dock] auto_hide`.
pub fn dockAutoHide(config: *Config) *bool {
    return &config.dock.auto_hide;
}

test "an accessor reaches its own field" {
    var config = Config{};
    const before = config.dock.enabled;
    dockEnabled(&config).* = !before;
    try std.testing.expectEqual(!before, config.dock.enabled);
}
