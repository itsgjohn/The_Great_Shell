// SPDX-License-Identifier: GPL-3.0-or-later
//! Edits the text of `shell.conf` one key at a time: set a key's value or
//! remove its line, keeping every other line (comments, blank lines, unknown
//! sections) byte for byte and in order. Nothing is checked here; the
//! writer validates values before it calls in. The lines are read the way
//! `ini_reader` reads them, so both agree on where a key lives.

const std = @import("std");

const comment_start = '#';
const section_open = '[';
const section_close = ']';
const assignment = '=';
const trim_characters = " \t\r";

/// What one line of the file is, as far as editing cares.
const LineKind = union(enum) {
    /// `[name]`; holds the trimmed name.
    section: []const u8,
    /// `key = value`; holds the trimmed key.
    entry: []const u8,
    /// A comment, a blank line, or text the reader would reject.
    other,
};

/// One line of the text. `end` is where its newline is (or the end of the
/// text); `next` is where the following line starts.
const Line = struct {
    start: usize,
    end: usize,
    next: usize,
};

/// Walks the lines of a text, remembering the section each one sits in.
const LineWalker = struct {
    text: []const u8,
    position: usize = 0,
    section: ?[]const u8 = null,

    fn next(self: *LineWalker) ?Line {
        if (self.position >= self.text.len) return null;
        const start = self.position;
        const newline = std.mem.indexOfScalarPos(u8, self.text, start, '\n');
        const end = newline orelse self.text.len;
        self.position = if (newline) |index| index + 1 else self.text.len;
        return .{ .start = start, .end = end, .next = self.position };
    }

    /// Classifies `line` and moves into its section when it is a header.
    fn kindOf(self: *LineWalker, line: Line) LineKind {
        const kind = classify(self.text[line.start..line.end]);
        if (kind == .section) self.section = kind.section;
        return kind;
    }

    /// True when the walker sits in `[section]`.
    fn isIn(self: *const LineWalker, section: []const u8) bool {
        const current = self.section orelse return false;
        return std.mem.eql(u8, current, section);
    }
};

fn classify(raw_line: []const u8) LineKind {
    const line = std.mem.trim(u8, raw_line, trim_characters);
    if (line.len == 0 or line[0] == comment_start) return .other;
    if (line[0] == section_open) {
        if (line[line.len - 1] != section_close) return .other;
        return .{ .section = std.mem.trim(u8, line[1 .. line.len - 1], trim_characters) };
    }
    const split = std.mem.indexOfScalar(u8, line, assignment) orelse return .other;
    return .{ .entry = std.mem.trim(u8, line[0..split], trim_characters) };
}

/// The line ending the text already uses, so added lines match it.
fn lineEnding(text: []const u8) []const u8 {
    return if (std.mem.indexOf(u8, text, "\r\n") != null) "\r\n" else "\n";
}

/// Where the key's line is and where a new line for it would go.
const KeyPlace = struct {
    /// The key's last line in the section; the reader lets the last one win.
    last_match: ?Line = null,
    /// The last header or key line of the section, to append after.
    last_in_section: ?Line = null,
};

fn findKey(text: []const u8, section: []const u8, key: []const u8) KeyPlace {
    var place = KeyPlace{};
    var walker = LineWalker{ .text = text };
    while (walker.next()) |line| {
        const kind = walker.kindOf(line);
        if (!walker.isIn(section)) continue;
        switch (kind) {
            .section => place.last_in_section = line,
            .entry => |entry_key| {
                place.last_in_section = line;
                if (std.mem.eql(u8, entry_key, key)) place.last_match = line;
            },
            .other => {},
        }
    }
    return place;
}

/// Returns a copy of `text` where `[section] key` is `value`. The key's line
/// keeps its indentation and the spacing before `=`; a missing key is added
/// after the section's last key; a missing section is added at the end.
/// `value` must be one line. The caller frees the result with `allocator`.
pub fn setValue(allocator: std.mem.Allocator, text: []const u8, section: []const u8, key: []const u8, value: []const u8) std.mem.Allocator.Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    writeWithValue(&out.writer, text, section, key, value) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

fn writeWithValue(out: *std.Io.Writer, text: []const u8, section: []const u8, key: []const u8, value: []const u8) std.Io.Writer.Error!void {
    const ending = lineEnding(text);
    const place = findKey(text, section, key);
    if (place.last_match) |line| {
        const raw = text[line.start..line.end];
        const split = std.mem.indexOfScalar(u8, raw, assignment).?;
        try out.writeAll(text[0 .. line.start + split + 1]);
        try out.print(" {s}", .{value});
        if (std.mem.endsWith(u8, raw, "\r")) try out.writeByte('\r');
        try out.writeAll(text[line.end..]);
        return;
    }
    if (place.last_in_section) |line| {
        try out.writeAll(text[0..line.next]);
        // The section's last line may be the file's last, without a newline.
        if (line.next == line.end) try out.writeAll(ending);
        try out.print("{s} = {s}{s}", .{ key, value, ending });
        try out.writeAll(text[line.next..]);
        return;
    }
    try out.writeAll(text);
    if (text.len != 0) {
        if (text[text.len - 1] != '\n') try out.writeAll(ending);
        try out.writeAll(ending);
    }
    try out.print("[{s}]{s}{s} = {s}{s}", .{ section, ending, key, value, ending });
}

/// Returns a copy of `text` without any `key` line in `[section]`, so the
/// default applies again. Every line of the key goes, since an earlier
/// duplicate would otherwise take over. The caller frees the result.
pub fn removeKey(allocator: std.mem.Allocator, text: []const u8, section: []const u8, key: []const u8) std.mem.Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var walker = LineWalker{ .text = text };
    while (walker.next()) |line| {
        const kind = walker.kindOf(line);
        const is_key = kind == .entry and std.mem.eql(u8, kind.entry, key);
        if (is_key and walker.isIn(section)) continue;
        try out.appendSlice(allocator, text[line.start..line.next]);
    }
    return out.toOwnedSlice(allocator);
}

const testing = std.testing;

fn expectSet(before: []const u8, section: []const u8, key: []const u8, value: []const u8, after: []const u8) !void {
    const result = try setValue(testing.allocator, before, section, key, value);
    defer testing.allocator.free(result);
    try testing.expectEqualStrings(after, result);
}

fn expectRemoved(before: []const u8, section: []const u8, key: []const u8, after: []const u8) !void {
    const result = try removeKey(testing.allocator, before, section, key);
    defer testing.allocator.free(result);
    try testing.expectEqualStrings(after, result);
}

test "an existing value is replaced in place and comments stay" {
    try expectSet(
        "# my bar\n[bar]\n# areas\nright = clock\nheight = 40\n\n[clock]\nseconds = true\n",
        "bar",
        "right",
        "clock, tray",
        "# my bar\n[bar]\n# areas\nright = clock, tray\nheight = 40\n\n[clock]\nseconds = true\n",
    );
}

test "indentation and the spacing before = are kept" {
    try expectSet("[bar]\n  height\t= 40\n", "bar", "height", "50", "[bar]\n  height\t= 50\n");
    try expectSet("[bar]\nheight=40", "bar", "height", "50", "[bar]\nheight= 50");
}

test "a missing key goes after the section's last key, before trailing comments" {
    try expectSet(
        "[bar]\nheight = 40\n\n# about the clock\n[clock]\nseconds = true\n",
        "bar",
        "right",
        "tray",
        "[bar]\nheight = 40\nright = tray\n\n# about the clock\n[clock]\nseconds = true\n",
    );
    try expectSet("[bar]\n[clock]\n", "bar", "height", "50", "[bar]\nheight = 50\n[clock]\n");
    try expectSet("[bar]", "bar", "height", "50", "[bar]\nheight = 50\n");
}

test "a missing section is added at the end after a blank line" {
    try expectSet("[bar]\nheight = 40\n", "osd", "enabled", "true", "[bar]\nheight = 40\n\n[osd]\nenabled = true\n");
    try expectSet("# only a comment", "osd", "enabled", "true", "# only a comment\n\n[osd]\nenabled = true\n");
    try expectSet("", "osd", "enabled", "true", "[osd]\nenabled = true\n");
}

test "the last of duplicate keys is the one replaced, as the reader lets it win" {
    try expectSet(
        "[bar]\nheight = 30\nheight = 40\n",
        "bar",
        "height",
        "50",
        "[bar]\nheight = 30\nheight = 50\n",
    );
}

test "a section written twice is one section" {
    try expectSet(
        "[bar]\nheight = 30\n[clock]\nseconds = true\n[bar]\nleft = tags\n",
        "bar",
        "right",
        "clock",
        "[bar]\nheight = 30\n[clock]\nseconds = true\n[bar]\nleft = tags\nright = clock\n",
    );
    try expectSet(
        "[bar]\nheight = 30\n[clock]\n[bar]\n",
        "bar",
        "height",
        "50",
        "[bar]\nheight = 50\n[clock]\n[bar]\n",
    );
}

test "the same key in another section or an unknown section is left alone" {
    try expectSet(
        "[mystery]\nenabled = maybe\n[osd]\nenabled = false\n",
        "osd",
        "enabled",
        "true",
        "[mystery]\nenabled = maybe\n[osd]\nenabled = true\n",
    );
}

test "CRLF files keep their line endings" {
    try expectSet("[bar]\r\nheight = 40\r\n", "bar", "height", "50", "[bar]\r\nheight = 50\r\n");
    try expectSet("[bar]\r\nheight = 40\r\n", "bar", "left", "tags", "[bar]\r\nheight = 40\r\nleft = tags\r\n");
    try expectSet("[bar]\r\n", "osd", "enabled", "true", "[bar]\r\n\r\n[osd]\r\nenabled = true\r\n");
}

test "spaced headers and keys are found as the reader finds them" {
    try expectSet("[ bar ]\n  height = 40\n", "bar", "height", "50", "[ bar ]\n  height = 50\n");
}

test "a reset removes every line of the key in its section only" {
    try expectRemoved(
        "# top\n[bar]\nheight = 30\n# note\nheight = 40\nleft = tags\n[mystery]\nheight = 9\n",
        "bar",
        "height",
        "# top\n[bar]\n# note\nleft = tags\n[mystery]\nheight = 9\n",
    );
    try expectRemoved("[bar]\r\nheight = 30\r\nleft = tags", "bar", "left", "[bar]\r\nheight = 30\r\n");
    try expectRemoved("[bar]\nleft = tags\n", "bar", "height", "[bar]\nleft = tags\n");
}
