// SPDX-License-Identifier: GPL-3.0-or-later
//! Fills a `Config` from the text of `shell.conf`. Bad values reject the
//! whole text; unknown sections and keys are reported as warnings and
//! skipped. Nothing is logged here, the caller decides what to print.
//! This file finds the section of each entry; the `apply/` files hold the
//! keys of each section group.

const std = @import("std");
const ini_reader = @import("ini_reader.zig");
const schema = @import("schema.zig");
const value_parser = @import("value_parser.zig");
const theme = @import("../theme.zig");
const appearance = @import("apply/appearance.zig");
const bar = @import("apply/bar.zig");
const overlays = @import("apply/overlays.zig");
const controls = @import("apply/controls.zig");
const dock = @import("apply/dock.zig");
const desktop_clock = @import("apply/desktop_clock.zig");
const wallpaper = @import("apply/wallpaper.zig");
const screenshot = @import("apply/screenshot.zig");
const from_catalog = @import("apply/from_catalog.zig");
const test_kit = @import("apply/test_kit.zig");

const Config = schema.Config;
const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;

/// Why `applyText` rejected the text; details are in the `Diagnostic`.
pub const ApplyError = ini_reader.ReadError || value_parser.ValueError;

/// Something in the file that is ignored. `key` is empty for an unknown
/// section; `value` is set for an unknown name in a list value.
pub const Warning = struct {
    line_number: usize,
    section: []const u8,
    key: []const u8,
    value: []const u8 = "",
};

/// Where warnings go. `context` is handed back to `report` unchanged.
pub const WarningSink = struct {
    context: *anyopaque,
    report: *const fn (context: *anyopaque, warning: Warning) void,
};

const Section = enum {
    theme,
    bar,
    clock,
    tray,
    launcher,
    notifications,
    power,
    clipboard,
    osd,
    lock,
    overview,
    controls,
    dock,
    desktop_clock,
    wallpaper,
    polkit,
    keyring,
    settings,
    screenshot,
    animation,
};

/// Reads `text` on top of the defaults. On error `diagnostic` holds the line
/// and message. Each unknown section is reported once, unknown keys each time.
pub fn applyText(text: []const u8, diagnostic: *Diagnostic, warnings: WarningSink) ApplyError!Config {
    var config = Config{};
    var reader = ini_reader.IniReader.init(text, diagnostic);
    var last_unknown_section: ?[]const u8 = null;
    while (try reader.next()) |entry| {
        diagnostic.line_number = entry.line_number;
        const section = std.meta.stringToEnum(Section, entry.section) orelse {
            if (last_unknown_section == null or last_unknown_section.?.ptr != entry.section.ptr) {
                warnings.report(warnings.context, .{ .line_number = entry.line_number, .section = entry.section, .key = "" });
                last_unknown_section = entry.section;
            }
            continue;
        };
        const known = try applyEntry(&config, section, entry, diagnostic, warnings);
        if (!known) warnings.report(warnings.context, .{ .line_number = entry.line_number, .section = entry.section, .key = entry.key });
    }
    return config;
}

/// Sets one field, from the catalog when it describes the key, else by the
/// section's hand-written code. Returns false when the key does not exist in the section.
/// `warnings` takes the unknown names of list values that skip them.
fn applyEntry(config: *Config, section: Section, entry: Entry, diagnostic: *Diagnostic, warnings: WarningSink) ApplyError!bool {
    if (try from_catalog.applyFromCatalog(config, entry, diagnostic)) return true;
    return switch (section) {
        .theme => appearance.applyTheme(&config.theme, entry, diagnostic),
        .bar => bar.applyBar(&config.bar, entry, diagnostic),
        .clock => bar.applyClock(&config.clock, entry, diagnostic),
        .tray => bar.applyTray(&config.tray, entry, diagnostic),
        .clipboard => overlays.applyClipboard(&config.clipboard, entry, diagnostic),
        .launcher => overlays.applyLauncher(&config.launcher, entry, diagnostic),
        .notifications => overlays.applyNotifications(&config.notifications, entry, diagnostic),
        .power => overlays.applyPower(&config.power, entry, diagnostic),
        .osd => overlays.applyOsd(&config.osd, entry, diagnostic),
        .lock => overlays.applyLock(&config.lock, entry, diagnostic),
        .overview => overlays.applyOverview(&config.overview, entry, diagnostic),
        .controls => controls.applyControls(&config.controls, entry, diagnostic, warnings),
        .dock => dock.applyDock(&config.dock, entry, diagnostic),
        .desktop_clock => desktop_clock.applyDesktopClock(&config.desktop_clock, entry, diagnostic),
        .wallpaper => wallpaper.applyWallpaper(&config.wallpaper, entry, diagnostic),
        .polkit => overlays.applyPolkit(&config.polkit, entry, diagnostic),
        .keyring => overlays.applySwitch(&config.keyring, entry, diagnostic),
        .settings => overlays.applySwitch(&config.settings, entry, diagnostic),
        .screenshot => screenshot.applyScreenshot(&config.screenshot, entry, diagnostic),
        .animation => appearance.applyAnimation(&config.animation, entry, diagnostic),
    };
}

test "empty text gives the default config" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try applyText("", &diagnostic, collector.sink());
    try std.testing.expectEqualDeep(Config{}, config);
    try std.testing.expectEqual(@as(usize, 0), collector.count);
}

test "every value type is applied" {
    const text =
        \\# a comment
        \\[theme]
        \\surface = #3060a0
        \\source = matugen
        \\colors_file = /tmp/colors.json
        \\icon_font = Material Icons
        \\surface_container = #102030
        \\on_error_container = #405060
        \\[bar]
        \\position = bottom
        \\height = 48
        \\enabled = false
        \\left = tags, tray
        \\center =
        \\label_icon = home
        \\popouts = false
        \\[tray]
        \\icon_theme = Papirus
        \\[clipboard]
        \\max_entries = 200
        \\images = false
        \\persist_starred = false
        \\[osd]
        \\enabled = true
        \\[launcher]
        \\enabled = false
        \\[animation]
        \\enabled = true
        \\duration_scale = 2.5
    ;
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try applyText(text, &diagnostic, collector.sink());
    try std.testing.expectEqual(@as(u32, 0x3060a0), config.theme.palette.surface.toXrgb());
    try std.testing.expectEqual(schema.ThemeSource.matugen, config.theme.source);
    try std.testing.expectEqualStrings("/tmp/colors.json", config.theme.colors_file.slice());
    try std.testing.expect(config.theme.pinned_roles.isSet(theme.Palette.roleIndex("surface").?));
    try std.testing.expect(!config.theme.pinned_roles.isSet(theme.Palette.roleIndex("scrim").?));
    try std.testing.expectEqual(schema.BarPosition.bottom, config.bar.position);
    try std.testing.expectEqual(@as(u32, 48), config.bar.height);
    try std.testing.expect(!config.bar.enabled);
    try std.testing.expectEqualSlices(schema.BarModule, &.{ .tags, .tray }, config.bar.left.slice());
    try std.testing.expectEqual(@as(usize, 0), config.bar.center.len);
    try std.testing.expectEqualStrings("Material Icons", config.theme.icon_font.slice());
    try std.testing.expectEqual(@as(u32, 0x102030), config.theme.palette.surface_container.toXrgb());
    try std.testing.expectEqual(@as(u32, 0x405060), config.theme.palette.on_error_container.toXrgb());
    try std.testing.expectEqualStrings("home", config.bar.label_icon.slice());
    try std.testing.expect(!config.bar.popouts);
    try std.testing.expectEqualStrings("Papirus", config.tray.icon_theme.slice());
    try std.testing.expectEqual(@as(u32, 200), config.clipboard.max_entries);
    try std.testing.expect(!config.clipboard.images);
    try std.testing.expect(!config.clipboard.persist_starred);
    try std.testing.expect(config.osd.enabled);
    try std.testing.expect(!config.launcher.enabled);
    try std.testing.expect(config.animation.enabled);
    try std.testing.expectEqual(@as(f32, 2.5), config.animation.duration_scale);
    try std.testing.expectEqual(@as(usize, 0), collector.count);
}

test "bad values reject the file with the right line" {
    try test_kit.expectRejected("[bar]\nheight = 15\n", 2);
    try test_kit.expectRejected("[bar]\nheight = 129\n", 2);
    try test_kit.expectRejected("[bar]\nheight = banana\n", 2);
    try test_kit.expectRejected("\n[bar]\nenabled = maybe\n", 3);
    try test_kit.expectRejected("[bar]\nposition = left\n", 2);
    try test_kit.expectRejected("[theme]\nsurface = red\n", 2);
    try test_kit.expectRejected("[theme]\nprimary = #12345\n", 2);
    try test_kit.expectRejected("[bar]\nleft = tags, nothing\n", 2);
    try test_kit.expectRejected("[bar]\nleft = tags,tags,tags,tags,tags,tags,tags,tags,tags\n", 2);
    try test_kit.expectRejected("[clipboard]\nmax_entries = 0\n", 2);
    try test_kit.expectRejected("[clipboard]\nmax_entry_bytes = 10\n", 2);
    const long_theme: [schema.max_name_length + 1]u8 = @splat('x');
    try test_kit.expectRejected("[tray]\nicon_theme = " ++ long_theme ++ "\n", 2);
    try test_kit.expectRejected("[osd]\nenabled = 1\n", 2);
    try test_kit.expectRejected("[animation]\nduration_scale = 5\n", 2);
    try test_kit.expectRejected("[animation]\nduration_scale = slow\n", 2);
    const long_name: [schema.max_name_length + 1]u8 = @splat('x');
    try test_kit.expectRejected("[theme]\nicon_font = " ++ long_name ++ "\n", 2);
}

test "syntax errors reject the file with the reader's line" {
    try test_kit.expectRejected("[bar]\nnonsense\n", 2);
    try test_kit.expectRejected("height = 40\n", 1);
}

test "unknown sections and keys warn and the rest applies" {
    const text =
        \\[bar]
        \\height = 50
        \\colour = blue
        \\[mystery]
        \\a = 1
        \\b = 2
        \\[clock]
        \\seconds = true
    ;
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try applyText(text, &diagnostic, collector.sink());
    try std.testing.expectEqual(@as(u32, 50), config.bar.height);
    try std.testing.expect(config.clock.seconds);
    try std.testing.expectEqual(@as(usize, 2), collector.count);
    try std.testing.expectEqualStrings("colour", collector.items[0].key);
    try std.testing.expectEqual(@as(usize, 3), collector.items[0].line_number);
    try std.testing.expectEqualStrings("mystery", collector.items[1].section);
    try std.testing.expectEqualStrings("", collector.items[1].key);
    try std.testing.expectEqual(@as(usize, 5), collector.items[1].line_number);
}

test "the polkit agent is off unless the config turns it on" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    try std.testing.expect(!(try applyText("", &diagnostic, collector.sink())).polkit.enabled);
    const config = try applyText("[polkit]\nenabled = true\nhelper = /x/helper\nhelper_socket = /x/socket\n", &diagnostic, collector.sink());
    try std.testing.expect(config.polkit.enabled);
    try std.testing.expectEqualStrings("/x/helper", config.polkit.helper.slice());
    try std.testing.expectEqualStrings("/x/socket", config.polkit.helper_socket.slice());
}

test "the keyring prompter is off unless the config turns it on" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    try std.testing.expect(!(try applyText("", &diagnostic, collector.sink())).keyring.enabled);
    const config = try applyText("[keyring]\nenabled = true\n", &diagnostic, collector.sink());
    try std.testing.expect(config.keyring.enabled);
    try std.testing.expectEqual(@as(usize, 0), collector.count);
}
