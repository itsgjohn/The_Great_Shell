// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the simple keys of `[desktop_clock]` live in a `Config`; see `catalog_targets.zig`.

const std = @import("std");
const schema = @import("../../config/schema.zig");
const catalog_targets = @import("../catalog_targets.zig");

const Config = schema.Config;
const choiceSetter = catalog_targets.choiceSetter;

/// `[desktop_clock] enabled`.
pub fn desktopClockEnabled(config: *Config) *bool {
    return &config.desktop_clock.enabled;
}

fn desktopClockFaceField(config: *Config) *schema.ClockFace {
    return &config.desktop_clock.face;
}

/// `[desktop_clock] face`.
pub const desktopClockFace = choiceSetter(schema.ClockFace, desktopClockFaceField);

fn desktopClockPositionField(config: *Config) *schema.ClockPosition {
    return &config.desktop_clock.position;
}

/// `[desktop_clock] position`.
pub const desktopClockPosition = choiceSetter(schema.ClockPosition, desktopClockPositionField);

/// `[desktop_clock] margin`.
pub fn desktopClockMargin(config: *Config) *u32 {
    return &config.desktop_clock.margin;
}

/// `[desktop_clock] size`.
pub fn desktopClockSize(config: *Config) *u32 {
    return &config.desktop_clock.size;
}

/// `[desktop_clock] date`.
pub fn desktopClockDate(config: *Config) *bool {
    return &config.desktop_clock.date;
}

/// `[desktop_clock] seconds`.
pub fn desktopClockSeconds(config: *Config) *bool {
    return &config.desktop_clock.seconds;
}

/// `[desktop_clock] format_12h`.
pub fn desktopClockFormat12h(config: *Config) *bool {
    return &config.desktop_clock.format_12h;
}

test "an accessor reaches its own field" {
    var config = Config{};
    const before = config.desktop_clock.enabled;
    desktopClockEnabled(&config).* = !before;
    try std.testing.expectEqual(!before, config.desktop_clock.enabled);
}
