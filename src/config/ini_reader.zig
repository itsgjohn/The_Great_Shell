// SPDX-License-Identifier: GPL-3.0-or-later
//! Reads the INI-style text of `shell.conf`: walks the lines and yields one
//! entry per `key = value`, plus a helper that splits comma separated lists.
//! Nothing is allocated; every result points into the text being read.

const std = @import("std");

const comment_start = '#';
const section_open = '[';
const section_close = ']';
const assignment = '=';
const list_separator = ',';
const trim_characters = " \t\r";

/// One `key = value` line together with the section it sits in.
pub const Entry = struct {
    section: []const u8,
    key: []const u8,
    value: []const u8,
    /// Counted from 1, so it can go straight into an error message.
    line_number: usize,
};

/// What the reader reports when it stops on a syntax error.
pub const Diagnostic = struct {
    line_number: usize = 0,
    message: []const u8 = "",
};

/// The only way reading can fail; details are in the `Diagnostic`.
pub const ReadError = error{SyntaxError};

/// Walks `text` line by line. `diagnostic` must outlive the reader; it is
/// filled in when `next` returns `error.SyntaxError`.
pub const IniReader = struct {
    lines: std.mem.SplitIterator(u8, .scalar),
    diagnostic: *Diagnostic,
    section: ?[]const u8 = null,
    line_number: usize = 0,

    /// Starts reading at the first line of `text`.
    pub fn init(text: []const u8, diagnostic: *Diagnostic) IniReader {
        return .{
            .lines = std.mem.splitScalar(u8, text, '\n'),
            .diagnostic = diagnostic,
        };
    }

    /// Returns the next entry, or null at the end of the text. Comments,
    /// blank lines and section headers are consumed without being returned.
    pub fn next(self: *IniReader) ReadError!?Entry {
        while (self.lines.next()) |raw_line| {
            self.line_number += 1;
            const line = std.mem.trim(u8, raw_line, trim_characters);
            if (line.len == 0 or line[0] == comment_start) continue;
            if (line[0] == section_open) {
                try self.startSection(line);
                continue;
            }
            return try self.parseEntry(line);
        }
        return null;
    }

    fn startSection(self: *IniReader, line: []const u8) ReadError!void {
        const close = std.mem.indexOfScalar(u8, line, section_close) orelse
            return self.fail("section header is missing ']'");
        if (close != line.len - 1) return self.fail("unexpected text after ']'");
        const name = std.mem.trim(u8, line[1..close], trim_characters);
        if (name.len == 0) return self.fail("section name is empty");
        self.section = name;
    }

    fn parseEntry(self: *IniReader, line: []const u8) ReadError!Entry {
        const split = std.mem.indexOfScalar(u8, line, assignment) orelse
            return self.fail("expected 'key = value', a [section] or a # comment");
        const key = std.mem.trim(u8, line[0..split], trim_characters);
        if (key.len == 0) return self.fail("key is empty");
        const section = self.section orelse return self.fail("key comes before any [section]");
        return .{
            .section = section,
            .key = key,
            .value = std.mem.trim(u8, line[split + 1 ..], trim_characters),
            .line_number = self.line_number,
        };
    }

    fn fail(self: *IniReader, message: []const u8) ReadError {
        self.diagnostic.* = .{ .line_number = self.line_number, .message = message };
        return error.SyntaxError;
    }
};

/// Iterator over the trimmed items of a comma separated value.
pub const ListIterator = struct {
    parts: ?std.mem.SplitIterator(u8, .scalar),

    /// Returns the next item, or null when the list is used up.
    pub fn next(self: *ListIterator) ?[]const u8 {
        const parts = &(self.parts orelse return null);
        const part = parts.next() orelse return null;
        return std.mem.trim(u8, part, trim_characters);
    }
};

/// Splits `value` at commas. An empty value is an empty list, not one empty item.
pub fn splitList(value: []const u8) ListIterator {
    if (value.len == 0) return .{ .parts = null };
    return .{ .parts = std.mem.splitScalar(u8, value, list_separator) };
}

fn expectSyntaxError(text: []const u8, line_number: usize, message: []const u8) !void {
    var diagnostic = Diagnostic{};
    var reader = IniReader.init(text, &diagnostic);
    while (reader.next()) |entry| {
        if (entry == null) return error.TestExpectedError;
    } else |err| try std.testing.expectEqual(error.SyntaxError, err);
    try std.testing.expectEqual(line_number, diagnostic.line_number);
    try std.testing.expectEqualStrings(message, diagnostic.message);
}

test "comments and blank lines are skipped" {
    var diagnostic = Diagnostic{};
    var reader = IniReader.init("# top\n\n  \n[a]\n# inside\nk = v\n", &diagnostic);
    const entry = (try reader.next()).?;
    try std.testing.expectEqualStrings("k", entry.key);
    try std.testing.expectEqual(@as(usize, 6), entry.line_number);
    try std.testing.expectEqual(null, try reader.next());
}

test "entries carry their section" {
    var diagnostic = Diagnostic{};
    var reader = IniReader.init("[bar]\nheight = 40\n[clock]\nseconds = true", &diagnostic);
    const first = (try reader.next()).?;
    try std.testing.expectEqualStrings("bar", first.section);
    try std.testing.expectEqualStrings("height", first.key);
    try std.testing.expectEqualStrings("40", first.value);
    const second = (try reader.next()).?;
    try std.testing.expectEqualStrings("clock", second.section);
    try std.testing.expectEqualStrings("true", second.value);
    try std.testing.expectEqual(@as(usize, 4), second.line_number);
    try std.testing.expectEqual(null, try reader.next());
}

test "spaces and carriage returns are trimmed" {
    var diagnostic = Diagnostic{};
    var reader = IniReader.init("  [ bar ]  \r\n  key\t=   spaced value  \r\n", &diagnostic);
    const entry = (try reader.next()).?;
    try std.testing.expectEqualStrings("bar", entry.section);
    try std.testing.expectEqualStrings("key", entry.key);
    try std.testing.expectEqualStrings("spaced value", entry.value);
}

test "a hash inside a value is kept" {
    var diagnostic = Diagnostic{};
    var reader = IniReader.init("[theme]\nsurface = #17161d\n", &diagnostic);
    try std.testing.expectEqualStrings("#17161d", (try reader.next()).?.value);
}

test "an empty value and a second equals sign are allowed" {
    var diagnostic = Diagnostic{};
    var reader = IniReader.init("[a]\nleft =\nx = a=b\n", &diagnostic);
    try std.testing.expectEqualStrings("", (try reader.next()).?.value);
    try std.testing.expectEqualStrings("a=b", (try reader.next()).?.value);
}

test "a line that is nothing known is a syntax error" {
    try expectSyntaxError("[a]\n\nwhat is this\n", 3, "expected 'key = value', a [section] or a # comment");
}

test "a section without a closing bracket is a syntax error" {
    try expectSyntaxError("# c\n[bar\n", 2, "section header is missing ']'");
}

test "text after a section header is a syntax error" {
    try expectSyntaxError("[bar] x\n", 1, "unexpected text after ']'");
}

test "an empty section name is a syntax error" {
    try expectSyntaxError("[a]\nk = v\n[  ]\n", 3, "section name is empty");
}

test "an empty key is a syntax error" {
    try expectSyntaxError("[a]\n = v\n", 2, "key is empty");
}

test "a key before any section is a syntax error" {
    try expectSyntaxError("\nk = v\n", 2, "key comes before any [section]");
}

test "lists are split and trimmed" {
    var items = splitList(" tags ,title,  clock");
    try std.testing.expectEqualStrings("tags", items.next().?);
    try std.testing.expectEqualStrings("title", items.next().?);
    try std.testing.expectEqualStrings("clock", items.next().?);
    try std.testing.expectEqual(null, items.next());
}

test "an empty value is an empty list" {
    var items = splitList("");
    try std.testing.expectEqual(null, items.next());
}

test "a single item is a list of one" {
    var items = splitList("tags");
    try std.testing.expectEqualStrings("tags", items.next().?);
    try std.testing.expectEqual(null, items.next());
}
