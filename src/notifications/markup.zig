// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns a notification body into plain text for the card. Senders may use
//! the spec's simple markup (`<b>`, `<i>`, `<u>`, `<a href=...>`, `<img>`);
//! the card draws one plain font, so tags are dropped, the five XML entities
//! become their characters, and line breaks become spaces (the card wraps
//! the text itself).

const std = @import("std");

const Entity = struct { name: []const u8, character: u8 };

/// The entities the spec allows, written without `&` and `;`.
const entities = [_]Entity{
    .{ .name = "amp", .character = '&' },
    .{ .name = "lt", .character = '<' },
    .{ .name = "gt", .character = '>' },
    .{ .name = "quot", .character = '"' },
    .{ .name = "apos", .character = '\'' },
};

/// Longest entity name looked for after an `&`.
const max_entity_length = 4;

/// Writes `text` without markup into `buffer` and returns the used part.
/// The result is never longer than `text`, so a buffer of the same size
/// always fits. Runs of spaces are kept to one.
pub fn strip(text: []const u8, buffer: []u8) []const u8 {
    var length: usize = 0;
    var index: usize = 0;
    while (index < text.len and length < buffer.len) {
        const byte = text[index];
        if (byte == '<') {
            if (tagEnd(text, index)) |end| {
                index = end;
                continue;
            }
        }
        if (byte == '&') {
            if (entityAt(text[index..])) |found| {
                length = append(buffer, length, found.character);
                index += found.name.len + 2;
                continue;
            }
        }
        const plain = if (isLineBreak(byte) or byte == '\t') ' ' else byte;
        length = append(buffer, length, plain);
        index += 1;
    }
    return std.mem.trim(u8, buffer[0..length], " ");
}

// Adds `byte` unless it would make a second space in a row.
fn append(buffer: []u8, length: usize, byte: u8) usize {
    if (byte == ' ' and length > 0 and buffer[length - 1] == ' ') return length;
    buffer[length] = byte;
    return length + 1;
}

// The index after the tag that starts at `start`, or null for a `<`
// without a closing `>`, which is plain text.
fn tagEnd(text: []const u8, start: usize) ?usize {
    const close = std.mem.indexOfScalarPos(u8, text, start, '>') orelse return null;
    return close + 1;
}

fn entityAt(text: []const u8) ?Entity {
    const limit = @min(text.len, max_entity_length + 2);
    const semicolon = std.mem.indexOfScalar(u8, text[0..limit], ';') orelse return null;
    const name = text[1..semicolon];
    for (entities) |entity| {
        if (std.mem.eql(u8, entity.name, name)) return entity;
    }
    return null;
}

fn isLineBreak(byte: u8) bool {
    return byte == '\n' or byte == '\r';
}

const testing = std.testing;

fn expectStripped(expected: []const u8, text: []const u8) !void {
    var buffer: [128]u8 = undefined;
    try testing.expectEqualStrings(expected, strip(text, &buffer));
}

test "tags are dropped and their text kept" {
    try expectStripped("Hello world", "<b>Hello</b> <i>world</i>");
    try expectStripped("see here", "see <a href=\"https://x\">here</a>");
}

test "entities become characters" {
    try expectStripped("a & b < c > d \" '", "a &amp; b &lt; c &gt; d &quot; &apos;");
    try expectStripped("&unknown; stays", "&unknown; stays");
}

test "line breaks become single spaces" {
    try expectStripped("one two three", "one\n\ntwo\r\nthree\n");
}

test "a lone angle bracket is kept" {
    try expectStripped("1 < 2", "1 < 2");
}

test "a small buffer cuts the text" {
    var buffer: [4]u8 = undefined;
    try testing.expectEqualStrings("abcd", strip("abcdef", &buffer));
}
