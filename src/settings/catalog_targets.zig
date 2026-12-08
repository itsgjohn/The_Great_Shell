// SPDX-License-Identifier: GPL-3.0-or-later
//! Where each simple catalog setting lives in a `Config`. The catalog names
//! one small accessor per key, so the loader can set the field from the
//! catalog's kind and range without looking fields up by their name.
//! The accessors themselves live per section group in `targets/`. Keys
//! without an accessor (lists, palette roles, values with extra checks) keep
//! hand-written apply code in `config/apply/`.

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
    float: *const fn (config: *Config) *f32,
    /// Sets the enum field from one of its names; false when `name` is not
    /// one of them. An enum field has its own type, so one shared pointer
    /// type cannot reach it; a setter can.
    choice: *const fn (config: *Config, name: []const u8) bool,
    /// Free text of at most `schema.max_name_length` bytes.
    text: *const fn (config: *Config) *schema.Name,
    /// A path or command of at most `schema.max_path_length` bytes. Its
    /// catalog kind is `path`, or `text` for a command line.
    path: *const fn (config: *Config) *schema.Path,
};

/// Builds the setter of an enum field of type `T`. `field` returns the
/// field; the setter turns a name from the file into the enum value.
pub fn choiceSetter(comptime T: type, comptime field: fn (config: *Config) *T) *const fn (config: *Config, name: []const u8) bool {
    return struct {
        fn set(config: *Config, name: []const u8) bool {
            field(config).* = std.meta.stringToEnum(T, name) orelse return false;
            return true;
        }
    }.set;
}

fn testPositionField(config: *Config) *schema.BarPosition {
    return &config.bar.position;
}

test "a choice setter takes only the names of its enum" {
    const set = choiceSetter(schema.BarPosition, testPositionField);
    var config = Config{};
    try std.testing.expect(set(&config, "bottom"));
    try std.testing.expectEqual(schema.BarPosition.bottom, config.bar.position);
    try std.testing.expect(!set(&config, "left"));
    try std.testing.expectEqual(schema.BarPosition.bottom, config.bar.position);
}
