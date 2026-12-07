// SPDX-License-Identifier: GPL-3.0-or-later
//! The example configs shipped with the shell. The files live in `presets/`
//! and are compiled into the binary, so `preset apply` works when the binary
//! is installed alone. Also the pure parts of applying one: finding a preset
//! by name and naming the backup of the file it replaces.

const std = @import("std");
const apply = @import("../config/apply.zig");
const schema = @import("../config/schema.zig");
const catalog = @import("../settings/catalog.zig");
const ini_reader = @import("../config/ini_reader.zig");
const local_time = @import("../clock/local_time.zig");

/// One shipped config.
pub const Preset = struct {
    name: []const u8,
    text: []const u8,
};

/// Every preset, in the order `preset list` prints them.
pub const all = [_]Preset{
    .{ .name = "minimal", .text = @embedFile("preset_minimal") },
    .{ .name = "ryoku", .text = @embedFile("preset_ryoku") },
};

/// Room for a backup suffix such as `.bak-20260101-120000`.
pub const backup_suffix_capacity = 32;

const backup_prefix = ".bak-";
const backup_time_pattern = "%Y%m%d-%H%M%S";

/// The preset called `name`, or null.
pub fn find(name: []const u8) ?Preset {
    for (all) |preset| {
        if (std.mem.eql(u8, preset.name, name)) return preset;
    }
    return null;
}

/// Writes the path of the backup of `config_path` made at `epoch_seconds`
/// (local time) into `buffer`: `<config_path>.bak-YYYYmmdd-HHMMSS`.
pub fn backupPath(buffer: []u8, config_path: []const u8, epoch_seconds: i64) ![]const u8 {
    var stamp_buffer: [backup_suffix_capacity]u8 = undefined;
    const stamp = try local_time.formatPattern(epoch_seconds, &stamp_buffer, backup_time_pattern);
    return std.fmt.bufPrint(buffer, "{s}{s}{s}", .{ config_path, backup_prefix, stamp });
}

/// Like `backupPath` for the current time.
pub fn backupPathNow(buffer: []u8, config_path: []const u8) ![]const u8 {
    var stamp_buffer: [backup_suffix_capacity]u8 = undefined;
    const stamp = try local_time.formatPatternNow(&stamp_buffer, backup_time_pattern);
    return std.fmt.bufPrint(buffer, "{s}{s}{s}", .{ config_path, backup_prefix, stamp });
}

// Counts warnings and ignores what they say; the tests only need to know
// that there were none.
const WarningCounter = struct {
    count: usize = 0,

    fn sink(self: *WarningCounter) apply.WarningSink {
        return .{ .context = self, .report = countWarning };
    }

    fn countWarning(context: *anyopaque, _: apply.Warning) void {
        const self: *WarningCounter = @ptrCast(@alignCast(context));
        self.count += 1;
    }
};

fn loadPreset(preset: Preset, counter: *WarningCounter) !schema.Config {
    var diagnostic = ini_reader.Diagnostic{};
    return apply.applyText(preset.text, &diagnostic, counter.sink());
}

test "presets are found by name" {
    try std.testing.expectEqualStrings("minimal", find("minimal").?.name);
    try std.testing.expectEqualStrings("ryoku", find("ryoku").?.name);
    try std.testing.expectEqual(@as(?Preset, null), find("nope"));
    try std.testing.expectEqual(@as(?Preset, null), find(""));
}

test "the backup name carries the config path and a time stamp" {
    var buffer: [128]u8 = undefined;
    const path = try backupPath(&buffer, "/home/a/.config/ryoku/shell.conf", 0);
    try std.testing.expect(std.mem.startsWith(u8, path, "/home/a/.config/ryoku/shell.conf.bak-"));
    // Stamp is 8 digits, a dash and 6 digits, whatever the time zone.
    const stamp = path["/home/a/.config/ryoku/shell.conf.bak-".len..];
    try std.testing.expectEqual(@as(usize, 15), stamp.len);
    try std.testing.expectEqual(@as(u8, '-'), stamp[8]);
}

test "a backup name that does not fit is an error" {
    var tiny: [8]u8 = undefined;
    try std.testing.expectError(error.NoSpaceLeft, backupPath(&tiny, "/home/a/shell.conf", 0));
}

test "every preset loads without warnings" {
    for (all) |preset| {
        var counter = WarningCounter{};
        _ = try loadPreset(preset, &counter);
        try std.testing.expectEqual(@as(usize, 0), counter.count);
    }
}

test "minimal is the default config, key by key" {
    var counter = WarningCounter{};
    const loaded = try loadPreset(find("minimal").?, &counter);
    const defaults = schema.Config{};
    try std.testing.expect(loaded.theme.pinned_roles.eql(defaults.theme.pinned_roles));
    try expectSameValues(&defaults, &loaded);
}

// Compares every catalog key by the text it is written as, which avoids
// comparing the unused slots of fixed-size lists.
fn expectSameValues(expected: *const schema.Config, actual: *const schema.Config) !void {
    for (catalog.sections) |section| {
        for (section.settings) |setting| {
            var expected_buffer: [512]u8 = undefined;
            var actual_buffer: [512]u8 = undefined;
            var expected_text: std.Io.Writer = .fixed(&expected_buffer);
            var actual_text: std.Io.Writer = .fixed(&actual_buffer);
            _ = try catalog.valueText(expected, section.name, setting.key, &expected_text);
            _ = try catalog.valueText(actual, section.name, setting.key, &actual_text);
            try std.testing.expectEqualStrings(expected_text.buffered(), actual_text.buffered());
        }
    }
}

test "ryoku turns the shell's surfaces on" {
    var counter = WarningCounter{};
    const config = try loadPreset(find("ryoku").?, &counter);
    try std.testing.expect(config.animation.enabled);
    try std.testing.expectEqual(schema.ThemeSource.matugen, config.theme.source);
    try std.testing.expect(config.launcher.enabled and config.notifications.enabled and config.osd.enabled);
    try std.testing.expect(config.power.enabled and config.lock.enabled and config.overview.enabled);
    try std.testing.expect(config.clipboard.enabled and config.controls.enabled and config.dock.enabled);
    try std.testing.expect(config.desktop_clock.enabled and config.wallpaper.enabled and config.wallpaper.retheme);
    try std.testing.expect(config.polkit.enabled and config.keyring.enabled and config.settings.enabled);
    try std.testing.expect(config.screenshot.enabled);
    for ([_]schema.BarModule{ .tags, .title, .music, .tray, .audio, .network, .bluetooth, .battery, .controls, .clock }) |module| {
        try std.testing.expect(config.bar.shows(module));
    }
}

test "presets mention only keys the catalog knows" {
    for (all) |preset| {
        var section: []const u8 = "";
        var lines = std.mem.splitScalar(u8, preset.text, '\n');
        while (lines.next()) |raw| {
            const line = std.mem.trim(u8, raw, " \t");
            if (line.len == 0 or line[0] == '#') continue;
            if (line[0] == '[') {
                section = line[1 .. line.len - 1];
                try std.testing.expect(catalog.findSection(section) != null);
                continue;
            }
            const equals = std.mem.indexOfScalar(u8, line, '=').?;
            const key = std.mem.trim(u8, line[0..equals], " \t");
            try std.testing.expect(catalog.find(section, key) != null);
        }
    }
}
