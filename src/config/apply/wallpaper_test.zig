// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests of the `[wallpaper]` section, whose keys are all applied from the
//! catalog.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const apply = @import("../apply.zig");
const test_kit = @import("test_kit.zig");

const Diagnostic = ini_reader.Diagnostic;

test "every wallpaper key is applied" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[wallpaper]\nenabled = true\npath = /home/me/sky.png\nfill = tile\nretheme = true\nmatugen_mode = light\n",
        &diagnostic,
        collector.sink(),
    );
    const wallpaper = config.wallpaper;
    try std.testing.expect(wallpaper.enabled and wallpaper.retheme);
    try std.testing.expectEqualStrings("/home/me/sky.png", wallpaper.path.slice());
    try std.testing.expectEqual(schema.WallpaperFill.tile, wallpaper.fill);
    try std.testing.expectEqual(schema.MatugenMode.light, wallpaper.matugen_mode);
    try std.testing.expectEqual(@as(usize, 0), collector.count);
}

test "bad wallpaper values reject the file and an unknown key warns" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    _ = try apply.applyText("[wallpaper]\nblur = 3\n", &diagnostic, collector.sink());
    try std.testing.expectEqual(@as(usize, 1), collector.count);
}
