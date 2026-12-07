// SPDX-License-Identifier: GPL-3.0-or-later
//! Runs a `brightness up|down|set N` command: read the level, work out the
//! target, hand it to the setter, and say what percent it asked for.

const std = @import("std");
const schema = @import("../config/schema.zig");
const Backlight = @import("backlight.zig").Backlight;
const percent_maths = @import("percent.zig");
const setter = @import("brightness_setter.zig");
const osd_commands = @import("../osd/osd_commands.zig");

pub const ControlError = error{ NoBacklight, CannotReadBrightness } || setter.SetError;

/// Applies `change` to the backlight `osd` names (else the first one) and
/// returns the new percent. The OSD, if on, shows it when the level changes.
pub fn apply(io: std.Io, osd: *const schema.Osd, change: osd_commands.Change) ControlError!u8 {
    const backlight = Backlight.find(io, osd) orelse return error.NoBacklight;
    const level = backlight.readLevel(io) catch return error.CannotReadBrightness;
    const current = percent_maths.percentFromRaw(level.raw, level.max);
    const wanted = osd_commands.percentAfter(current, change);
    // Asked only when the percent differs, so `up` at 100 % writes nothing.
    if (wanted != current) try setter.setRaw(io, &backlight, percent_maths.rawFromPercent(wanted, level.max));
    return wanted;
}

test "a missing backlight is reported" {
    var osd = schema.Osd{};
    osd.backlight_dir = try schema.Path.of(".zig-cache/tmp/no-such-backlights");
    try std.testing.expectError(error.NoBacklight, apply(std.testing.io, &osd, .up));
}

test "asking for the level it already has changes nothing" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "panel");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "panel/brightness", .data = "255\n" });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "panel/max_brightness", .data = "255\n" });
    var buffer: [128]u8 = undefined;
    var osd = schema.Osd{};
    osd.backlight_dir = try schema.Path.of(try std.fmt.bufPrint(&buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path}));

    try std.testing.expectEqual(@as(u8, 100), try apply(std.testing.io, &osd, .up));
}
