// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the `[controls]` section. The section and toggle lists skip an
//! unknown name with a warning instead of rejecting the file, so a config
//! written for a newer shell (with a section this one lacks) still opens.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");
const apply = @import("../apply.zig");
const test_kit = @import("test_kit.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Applies one `[controls]` key; unknown list names go to `warnings`.
pub fn applyControls(target: *schema.Controls, entry: Entry, diagnostic: *Diagnostic, warnings: apply.WarningSink) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "edge")) {
        target.edge = try value_parser.parseEnum(schema.ControlsEdge, value, diagnostic);
    } else if (std.mem.eql(u8, key, "width")) {
        target.width = try value_parser.parseInt(value, schema.min_controls_width, schema.max_controls_width, diagnostic);
    } else if (std.mem.eql(u8, key, "sections")) {
        target.sections = parseNames(schema.SectionList, entry, warnings);
    } else if (std.mem.eql(u8, key, "toggles")) {
        target.toggles = parseNames(schema.ToggleList, entry, warnings);
    } else if (std.mem.eql(u8, key, "settings_command")) {
        target.settings_command = try value_parser.parsePath(value, diagnostic);
    } else return false;
    return true;
}

// Reads a comma separated list of names; unknown ones are reported and
// skipped, repeated ones are kept once.
fn parseNames(comptime List: type, entry: Entry, warnings: apply.WarningSink) List {
    const Item = @typeInfo(@FieldType(List, "items")).array.child;
    var list = List{};
    var names = ini_reader.splitList(entry.value);
    while (names.next()) |name| {
        const item = std.meta.stringToEnum(Item, name) orelse {
            warnings.report(warnings.context, .{ .line_number = entry.line_number, .section = entry.section, .key = entry.key, .value = name });
            continue;
        };
        _ = list.append(item);
    }
    return list;
}

test "the controls section is applied and checked" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[controls]\nenabled = true\nedge = left\nwidth = 420\nsections = media, header\ntoggles = dnd\nsettings_command = ryoku-settings --page bar\n",
        &diagnostic,
        collector.sink(),
    );
    try std.testing.expectEqual(@as(usize, 0), collector.count);
    const controls = config.controls;
    try std.testing.expect(controls.enabled);
    try std.testing.expectEqual(schema.ControlsEdge.left, controls.edge);
    try std.testing.expectEqual(@as(u32, 420), controls.width);
    try std.testing.expectEqualSlices(schema.ControlsSection, &.{ .media, .header }, controls.sections.slice());
    try std.testing.expectEqualSlices(schema.QuickToggle, &.{.dnd}, controls.toggles.slice());
    try std.testing.expectEqualStrings("ryoku-settings --page bar", controls.settings_command.slice());
    try test_kit.expectRejected("[controls]\nwidth = 100\n", 2);
    try test_kit.expectRejected("[controls]\nedge = top\n", 2);
}

test "unknown section and toggle names warn and are skipped" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[controls]\nsections = levels, vitals, levels, header\ntoggles = night_light, wifi\n",
        &diagnostic,
        collector.sink(),
    );
    try std.testing.expectEqualSlices(schema.ControlsSection, &.{ .levels, .header }, config.controls.sections.slice());
    try std.testing.expectEqualSlices(schema.QuickToggle, &.{.wifi}, config.controls.toggles.slice());
    try std.testing.expectEqual(@as(usize, 2), collector.count);
    try std.testing.expectEqualStrings("vitals", collector.items[0].value);
    try std.testing.expectEqualStrings("sections", collector.items[0].key);
    try std.testing.expectEqualStrings("night_light", collector.items[1].value);
    try std.testing.expectEqual(@as(usize, 3), collector.items[1].line_number);
}

test "an empty section list hides every section" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText("[controls]\nsections =\n", &diagnostic, collector.sink());
    try std.testing.expectEqual(@as(usize, 0), config.controls.sections.len);
}
