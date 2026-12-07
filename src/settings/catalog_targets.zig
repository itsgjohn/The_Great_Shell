// SPDX-License-Identifier: GPL-3.0-or-later
//! Where each simple catalog setting lives in a `Config`. The catalog names
//! one small accessor per key, so the loader can set the field from the
//! catalog's kind and range without looking fields up by their name.
//! Keys without an accessor (lists, palette roles, paths) keep hand-written
//! apply code in `config/apply/`.

const std = @import("std");
const schema = @import("../config/schema.zig");

const Config = schema.Config;

/// How the loader reaches the field of one setting. The tag must match the
/// setting's `Kind` tag; `catalog_test.zig` checks that.
pub const Target = union(enum) {
    /// No accessor: the key is applied by hand-written code.
    none,
    toggle: *const fn (config: *Config) *bool,
    int: *const fn (config: *Config) *u32,
    /// Sets the enum field from one of its names; false when `name` is not
    /// one of them. An enum field has its own type, so one shared pointer
    /// type cannot reach it; a setter can.
    choice: *const fn (config: *Config, name: []const u8) bool,
    text: *const fn (config: *Config) *schema.Name,
};

/// Builds the setter of an enum field of type `T`. `field` returns the
/// field; the setter turns a name from the file into the enum value.
fn choiceSetter(comptime T: type, comptime field: fn (config: *Config) *T) *const fn (config: *Config, name: []const u8) bool {
    return struct {
        fn set(config: *Config, name: []const u8) bool {
            field(config).* = std.meta.stringToEnum(T, name) orelse return false;
            return true;
        }
    }.set;
}

// [bar]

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

test "an accessor reaches its own field" {
    var config = Config{};
    barHeight(&config).* = 48;
    barPopouts(&config).* = false;
    try std.testing.expectEqual(@as(u32, 48), config.bar.height);
    try std.testing.expect(!config.bar.popouts);
}

test "a choice setter takes only the names of its enum" {
    var config = Config{};
    try std.testing.expect(barPosition(&config, "bottom"));
    try std.testing.expectEqual(schema.BarPosition.bottom, config.bar.position);
    try std.testing.expect(!barPosition(&config, "left"));
    try std.testing.expectEqual(schema.BarPosition.bottom, config.bar.position);
}
