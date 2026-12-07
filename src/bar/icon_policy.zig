// SPDX-License-Identifier: GPL-3.0-or-later
//! Decides when the bars need the icon font, so the default config never
//! loads one.

const std = @import("std");
const schema = @import("../config/schema.zig");

const indicator_modules = [_]schema.BarModule{ .audio, .network, .bluetooth, .battery, .music, .controls };

/// True when `config` draws an icon. Only a visible bar draws, so a hidden
/// bar's icon is not worth a font; the label icon and the indicators need it.
pub fn wantsIcons(config: *const schema.Config) bool {
    if (!config.bar.enabled) return false;
    if (config.bar.label_icon.len != 0) return true;
    for (indicator_modules) |module| {
        if (config.bar.shows(module)) return true;
    }
    return false;
}

/// True when `config` needs a different icon set from the one opened from
/// `held_family` (empty when none is open): opened, closed, or another family.
pub fn iconsChange(held_family: []const u8, config: *const schema.Config) bool {
    const wanted = wantsIcons(config);
    const tried = held_family.len != 0;
    if (wanted != tried) return true;
    if (!wanted) return false;
    return !std.mem.eql(u8, held_family, config.theme.icon_font.slice());
}

/// True when the launcher must open its own icon font: the bars have none
/// open and it has none yet.
pub fn launcherNeedsOwnIcons(bars_have_icons: bool, launcher_has_icons: bool) bool {
    return !bars_have_icons and !launcher_has_icons;
}

test "the launcher opens a font only when nobody has one" {
    try std.testing.expect(launcherNeedsOwnIcons(false, false));
    try std.testing.expect(!launcherNeedsOwnIcons(true, false));
    try std.testing.expect(!launcherNeedsOwnIcons(false, true));
}

test "the default config opens no icon font" {
    const config = schema.Config{ .bar = .{ .enabled = false } };
    try std.testing.expect(!iconsChange("", &config));
    try std.testing.expect(!wantsIcons(&(schema.Config{})));
}

test "icons change when the icon or its font changes" {
    var config = schema.Config{};
    try std.testing.expect(iconsChange("A", &config));
    config.bar.label_icon = try schema.Name.of("home");
    config.theme.icon_font = try schema.Name.of("A");
    try std.testing.expect(!iconsChange("A", &config));
    config.theme.icon_font = try schema.Name.of("B");
    try std.testing.expect(iconsChange("A", &config));
}

test "an indicator module needs the icon font even without a label icon" {
    var config = schema.Config{};
    config.bar.right = schema.ModuleList.of(&.{ .battery, .clock });
    try std.testing.expect(wantsIcons(&config));
    config.bar.enabled = false;
    try std.testing.expect(!wantsIcons(&config));
}
