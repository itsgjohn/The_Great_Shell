// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the `[wallpaper]` section. The function returns false for a key
//! the section lacks.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");
const apply = @import("../apply.zig");
const test_kit = @import("test_kit.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Applies one `[wallpaper]` key.
pub fn applyWallpaper(target: *schema.Wallpaper, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "path")) {
        target.path = try value_parser.parsePath(value, diagnostic);
    } else if (std.mem.eql(u8, key, "fill")) {
        target.fill = try value_parser.parseEnum(schema.WallpaperFill, value, diagnostic);
    } else if (std.mem.eql(u8, key, "retheme")) {
        target.retheme = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "matugen_mode")) {
        target.matugen_mode = try value_parser.parseEnum(schema.MatugenMode, value, diagnostic);
    } else return false;
    return true;
}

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
    try test_kit.expectRejected("[wallpaper]\nfill = fit\n", 2);
    try test_kit.expectRejected("[wallpaper]\nmatugen_mode = grey\n", 2);
    try test_kit.expectRejected("[wallpaper]\nenabled = maybe\n", 2);
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    _ = try apply.applyText("[wallpaper]\nblur = 3\n", &diagnostic, collector.sink());
    try std.testing.expectEqual(@as(usize, 1), collector.count);
}
