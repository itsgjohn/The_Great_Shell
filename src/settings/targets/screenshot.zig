// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the simple keys of `[screenshot]` live in a `Config`; see `catalog_targets.zig`.

const std = @import("std");
const schema = @import("../../config/schema.zig");
const catalog_targets = @import("../catalog_targets.zig");

const Config = schema.Config;

/// `[screenshot] enabled`.
pub fn screenshotEnabled(config: *Config) *bool {
    return &config.screenshot.enabled;
}

/// `[screenshot] copy`.
pub fn screenshotCopy(config: *Config) *bool {
    return &config.screenshot.copy;
}

/// `[screenshot] notify`.
pub fn screenshotNotify(config: *Config) *bool {
    return &config.screenshot.notify;
}

test "an accessor reaches its own field" {
    var config = Config{};
    const before = config.screenshot.enabled;
    screenshotEnabled(&config).* = !before;
    try std.testing.expectEqual(!before, config.screenshot.enabled);
}
