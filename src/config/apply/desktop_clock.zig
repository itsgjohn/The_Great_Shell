// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the `outputs` and `color` keys of `[desktop_clock]`; its other keys
//! come from the catalog. Returns false for a key it does not handle.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");
const theme = @import("../../theme.zig");
const apply = @import("../apply.zig");
const test_kit = @import("test_kit.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// The word that lists every output.
const all_outputs = "all";

/// Applies the `outputs` and `color` keys of `[desktop_clock]`; the other keys
/// come from the catalog.
pub fn applyDesktopClock(target: *schema.DesktopClock, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    if (std.mem.eql(u8, entry.key, "outputs")) {
        target.outputs = try parseOutputs(entry.value, diagnostic);
    } else if (std.mem.eql(u8, entry.key, "color")) {
        target.color = try parseRole(entry.value, diagnostic);
    } else return false;
    return true;
}

fn parseOutputs(text: []const u8, diagnostic: *Diagnostic) ValueError!schema.OutputList {
    var list = schema.OutputList{};
    if (std.mem.eql(u8, std.mem.trim(u8, text, " "), all_outputs)) return list;
    var names = ini_reader.splitList(text);
    while (names.next()) |item| {
        const name = try value_parser.parseName(item, diagnostic);
        list.append(name) catch return value_parser.fail(diagnostic, "too many outputs");
    }
    return list;
}

// Reads the name of a palette role.
fn parseRole(text: []const u8, diagnostic: *Diagnostic) ValueError!schema.Name {
    const name = try value_parser.parseName(text, diagnostic);
    if (!theme.Palette.hasRole(name.slice())) return value_parser.fail(diagnostic, "not a colour role");
    return name;
}

test "the desktop clock section is applied and checked" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[desktop_clock]\nenabled = true\nface = analog\nposition = bottom_right\nmargin = 10\nsize = 120\n" ++
            "date = false\nseconds = true\nformat_12h = true\noutputs = DP-1, HDMI-A-1\ncolor = primary\n",
        &diagnostic,
        collector.sink(),
    );
    try std.testing.expectEqual(@as(usize, 0), collector.count);
    const clock = config.desktop_clock;
    try std.testing.expect(clock.enabled and clock.seconds and clock.format_12h and !clock.date);
    try std.testing.expectEqual(schema.ClockFace.analog, clock.face);
    try std.testing.expectEqual(schema.ClockPosition.bottom_right, clock.position);
    try std.testing.expectEqual(@as(u32, 10), clock.margin);
    try std.testing.expectEqual(@as(u32, 120), clock.size);
    try std.testing.expect(clock.outputs.includes("HDMI-A-1") and !clock.outputs.includes("eDP-1"));
    try std.testing.expectEqualStrings("primary", clock.color.slice());
}

test "all outputs and bad values" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText("[desktop_clock]\noutputs = all\n", &diagnostic, collector.sink());
    try std.testing.expectEqual(@as(usize, 0), config.desktop_clock.outputs.len);
    try test_kit.expectRejected("[desktop_clock]\ncolor = chartreuse\n", 2);
}
