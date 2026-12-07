// SPDX-License-Identifier: GPL-3.0-or-later
//! The new file text a control asks for, worked out from the current value
//! text: flip a switch, step a number, pick the next choice or palette role,
//! and move, remove or add an item of an ordered list. Pure text in, text
//! out; the settings source writes the result through the config writer,
//! which still checks it the way loading would.

const std = @import("std");
const catalog = @import("catalog.zig");
const theme = @import("../theme.zig");
const ini_reader = @import("../config/ini_reader.zig");

/// Room for any value the file can hold (a path is the longest).
pub const max_value_bytes = 512;

/// What separates the items of a list value, as `value_text` writes it.
const list_separator = ", ";

/// The names of every palette role, the choices of a `role` setting.
pub const role_names = @typeInfo(theme.Palette).@"struct".field_names;

/// A value's text in a fixed buffer, so it can be kept and copied.
pub const ValueText = struct {
    bytes: [max_value_bytes]u8 = undefined,
    len: usize = 0,

    /// Builds one from `text`; fails when it does not fit.
    pub fn of(text: []const u8) error{ValueTooLong}!ValueText {
        if (text.len > max_value_bytes) return error.ValueTooLong;
        var value = ValueText{};
        @memcpy(value.bytes[0..text.len], text);
        value.len = text.len;
        return value;
    }

    /// The text.
    pub fn slice(self: *const ValueText) []const u8 {
        return self.bytes[0..self.len];
    }

    /// A writer that fills the buffer from the start.
    pub fn writer(self: *ValueText) std.Io.Writer {
        return .fixed(&self.bytes);
    }
};

/// Which way a step goes.
pub const Direction = enum { down, up };

/// `true` for `false` and the other way round.
pub fn flipped(current: []const u8) []const u8 {
    return if (std.mem.eql(u8, current, "true")) "false" else "true";
}

/// The whole number one step from `current`, kept within `range`. A value
/// that does not read as a number starts from the bottom of the range.
pub fn steppedInt(current: []const u8, range: catalog.IntRange, direction: Direction) error{ValueTooLong}!ValueText {
    const now = std.fmt.parseInt(u32, current, 10) catch range.min;
    const next = switch (direction) {
        .up => @min(now +| range.step, range.max),
        .down => @max(now -| range.step, range.min),
    };
    return printed("{d}", .{next});
}

/// The decimal one step from `current`, kept within `range`.
pub fn steppedFloat(current: []const u8, range: catalog.FloatRange, direction: Direction) error{ValueTooLong}!ValueText {
    const now = std.fmt.parseFloat(f32, current) catch range.min;
    const moved = switch (direction) {
        .up => now + range.step,
        .down => now - range.step,
    };
    return printed("{d}", .{std.math.clamp(moved, range.min, range.max)});
}

/// The choice before or after `current` in `values`, going round at the
/// ends. A value not in the list starts from the first one.
pub fn nextChoice(values: []const []const u8, current: []const u8, direction: Direction) []const u8 {
    const index = indexOf(values, current) orelse return values[0];
    return switch (direction) {
        .up => values[(index + 1) % values.len],
        .down => values[(index + values.len - 1) % values.len],
    };
}

/// The index of `name` in `values`, or null.
pub fn indexOf(values: []const []const u8, name: []const u8) ?usize {
    for (values, 0..) |value, index| {
        if (std.mem.eql(u8, value, name)) return index;
    }
    return null;
}

/// How many items the list value `text` holds.
pub fn itemCount(text: []const u8) usize {
    var count: usize = 0;
    var items = ini_reader.splitList(text);
    while (items.next()) |_| count += 1;
    return count;
}

/// The item of the list value `text` at `index`, or null.
pub fn itemAt(text: []const u8, index: usize) ?[]const u8 {
    var items = ini_reader.splitList(text);
    var position: usize = 0;
    while (items.next()) |item| : (position += 1) {
        if (position == index) return item;
    }
    return null;
}

/// The list with the item at `index` swapped with its neighbour on the
/// `direction` side (`down` is towards the start). Unchanged at an end.
pub fn movedItem(text: []const u8, index: usize, direction: Direction) error{ValueTooLong}!ValueText {
    const count = itemCount(text);
    const other = switch (direction) {
        .down => if (index == 0) index else index - 1,
        .up => if (index + 1 >= count) index else index + 1,
    };
    return rebuilt(text, .{ .swap = .{ index, other } });
}

/// The list without the item at `index`.
pub fn removedItem(text: []const u8, index: usize) error{ValueTooLong}!ValueText {
    return rebuilt(text, .{ .skip = index });
}

/// The list with `name` added at the end.
pub fn addedItem(text: []const u8, name: []const u8) error{ValueTooLong}!ValueText {
    var value = try rebuilt(text, .keep);
    var writer = std.Io.Writer.fixed(value.bytes[value.len..]);
    if (value.len > 0) writer.writeAll(list_separator) catch return error.ValueTooLong;
    writer.writeAll(name) catch return error.ValueTooLong;
    value.len += writer.end;
    return value;
}

const Change = union(enum) {
    keep,
    skip: usize,
    swap: [2]usize,
};

// Writes the items again, joined the way the file spells lists.
fn rebuilt(text: []const u8, change: Change) error{ValueTooLong}!ValueText {
    var value = ValueText{};
    var writer = value.writer();
    var written: usize = 0;
    for (0..itemCount(text)) |index| {
        const source_index = switch (change) {
            .keep => index,
            .skip => |skipped| if (index == skipped) continue else index,
            .swap => |pair| if (index == pair[0]) pair[1] else if (index == pair[1]) pair[0] else index,
        };
        if (written > 0) writer.writeAll(list_separator) catch return error.ValueTooLong;
        writer.writeAll(itemAt(text, source_index).?) catch return error.ValueTooLong;
        written += 1;
    }
    value.len = writer.end;
    return value;
}

fn printed(comptime format: []const u8, arguments: anytype) error{ValueTooLong}!ValueText {
    var value = ValueText{};
    var writer = value.writer();
    writer.print(format, arguments) catch return error.ValueTooLong;
    value.len = writer.end;
    return value;
}

/// Adds `text` to the end of `value`; text that would not fit is dropped
/// (no setting holds that much).
pub fn appendText(value: *ValueText, text: []const u8) void {
    if (value.len + text.len > value.bytes.len) return;
    @memcpy(value.bytes[value.len..][0..text.len], text);
    value.len += text.len;
}

/// The top two bits of a UTF-8 byte, and their value in a byte that
/// continues a character rather than starting one.
const utf8_top_bits = 0xc0;
const utf8_continuation = 0x80;

/// Where the last UTF-8 character of `text` starts, so Backspace removes a
/// whole character.
pub fn lastCharacterStart(text: []const u8) usize {
    var start = text.len;
    while (start > 0) {
        start -= 1;
        if (text[start] & utf8_top_bits != utf8_continuation) break;
    }
    return start;
}

const testing = std.testing;

test "a switch flips" {
    try testing.expectEqualStrings("false", flipped("true"));
    try testing.expectEqualStrings("true", flipped("false"));
}

test "numbers step and stay in range" {
    const range = catalog.IntRange{ .min = 10, .max = 40, .step = 4 };
    try testing.expectEqualStrings("40", (try steppedInt("38", range, .up)).slice());
    try testing.expectEqualStrings("10", (try steppedInt("12", range, .down)).slice());
    try testing.expectEqualStrings("14", (try steppedInt("nonsense", range, .up)).slice());
    const scale = catalog.FloatRange{ .min = 0.25, .max = 4, .step = 0.25 };
    try testing.expectEqualStrings("1.25", (try steppedFloat("1", scale, .up)).slice());
    try testing.expectEqualStrings("0.25", (try steppedFloat("0.25", scale, .down)).slice());
}

test "choices go round at both ends" {
    const values = [_][]const u8{ "top", "bottom", "center" };
    try testing.expectEqualStrings("bottom", nextChoice(&values, "top", .up));
    try testing.expectEqualStrings("top", nextChoice(&values, "center", .up));
    try testing.expectEqualStrings("center", nextChoice(&values, "top", .down));
    try testing.expectEqualStrings("top", nextChoice(&values, "left", .down));
    try testing.expect(indexOf(role_names, "primary") != null);
}

test "list items move, go and come" {
    const list = "tags, title, clock";
    try testing.expectEqual(@as(usize, 3), itemCount(list));
    try testing.expectEqual(@as(usize, 0), itemCount(""));
    try testing.expectEqualStrings("title", itemAt(list, 1).?);
    try testing.expectEqual(null, itemAt(list, 3));
    try testing.expectEqualStrings("title, tags, clock", (try movedItem(list, 1, .down)).slice());
    try testing.expectEqualStrings("tags, clock, title", (try movedItem(list, 1, .up)).slice());
    try testing.expectEqualStrings(list, (try movedItem(list, 0, .down)).slice());
    try testing.expectEqualStrings(list, (try movedItem(list, 2, .up)).slice());
    try testing.expectEqualStrings("tags, clock", (try removedItem(list, 1)).slice());
    try testing.expectEqualStrings("", (try removedItem("clock", 0)).slice());
    try testing.expectEqualStrings("tags, title, clock, tray", (try addedItem(list, "tray")).slice());
    try testing.expectEqualStrings("tray", (try addedItem("", "tray")).slice());
}

test "backspace removes a whole character and text is appended" {
    try testing.expectEqual(@as(usize, 2), lastCharacterStart("ab\xc3\xa9"));
    try testing.expectEqual(@as(usize, 0), lastCharacterStart(""));
    var value = try ValueText.of("ab");
    appendText(&value, "c");
    try testing.expectEqualStrings("abc", value.slice());
}
