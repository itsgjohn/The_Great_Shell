// SPDX-License-Identifier: GPL-3.0-or-later
//! Writes a config value back as the text `shell.conf` would hold for it,
//! so the settings window and `settings get` show what the file means, and
//! the catalog test can check that defaults survive a round trip.

const std = @import("std");
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");

/// What separates the items of a list value.
const list_separator = ", ";

/// Writes `value` (a field of a config section) as file text.
pub fn write(writer: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .bool => return writer.writeAll(if (value) "true" else "false"),
        .int => return writer.print("{d}", .{value}),
        .float => return writer.print("{d}", .{value}),
        .@"enum" => return writer.writeAll(@tagName(value)),
        else => {},
    }
    if (T == theme.Rgb) return writeColour(writer, value);
    if (T == schema.Name or T == schema.Path) return writer.writeAll(value.slice());
    // What is left are the fixed-capacity lists: an `items` array and a `len`.
    try writeList(writer, value.items[0..value.len]);
}

/// Writes `#rrggbb`.
pub fn writeColour(writer: *std.Io.Writer, colour: theme.Rgb) std.Io.Writer.Error!void {
    return writer.print("#{x:0>2}{x:0>2}{x:0>2}", .{ colour.red, colour.green, colour.blue });
}

fn writeList(writer: *std.Io.Writer, items: anytype) std.Io.Writer.Error!void {
    for (items, 0..) |item, index| {
        if (index > 0) try writer.writeAll(list_separator);
        try write(writer, item);
    }
}

fn expectText(expected: []const u8, value: anytype) !void {
    var buffer: [128]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try write(&writer, value);
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

test "plain values are written as the file spells them" {
    try expectText("true", true);
    try expectText("36", @as(u32, 36));
    try expectText("1", @as(f32, 1.0));
    try expectText("2.5", @as(f32, 2.5));
    try expectText("bottom_left", schema.NotificationCorner.bottom_left);
    try expectText("foot", try schema.Name.of("foot"));
    try expectText("", schema.Path{});
    try expectText("#0a1b2c", theme.Rgb.fromXrgb(0x0a1b2c));
}

test "lists are joined with commas" {
    try expectText("tags, clock", schema.ModuleList.of(&.{ .tags, .clock }));
    try expectText("", schema.ModuleList{});
    try expectText("dnd, wifi", schema.ToggleList.of(&.{ .dnd, .wifi }));
    var pins = schema.PinList{};
    try pins.append(try schema.Name.of("foot"));
    try pins.append(try schema.Name.of("firefox"));
    try expectText("foot, firefox", pins);
}
