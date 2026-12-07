// SPDX-License-Identifier: GPL-3.0-or-later
//! Breaks a string into a few lines that each fit a pixel width, breaking at
//! spaces where it can. The last line that is allowed gets an ellipsis when
//! the text does not end there. Used for notification bodies.

const std = @import("std");
const Font = @import("font.zig").Font;
const font_face = @import("font_face.zig");
const defaults = @import("defaults.zig");
const fit_text = @import("fit_text.zig");

/// Most lines `wrap` makes.
pub const max_lines = 4;

/// The lines `wrap` made. Lines point into the text or, for an elided last
/// line, into `last_line_buffer`, so the result must not be copied away
/// from it while the lines are used.
pub const Lines = struct {
    items: [max_lines][]const u8 = undefined,
    count: usize = 0,
    last_line_buffer: [fit_text.buffer_capacity]u8 = undefined,

    /// The lines made, top first.
    pub fn slice(self: *const Lines) []const []const u8 {
        return self.items[0..self.count];
    }
};

/// Breaks `text` into at most `line_limit` (up to `max_lines`) lines no
/// wider than `max_width` pixels and stores them in `lines`.
pub fn wrap(font: *Font, text: []const u8, max_width: u32, line_limit: usize, lines: *Lines) !void {
    lines.count = 0;
    var rest = std.mem.trim(u8, text, " ");
    const limit = @min(line_limit, max_lines);
    while (rest.len > 0 and lines.count < limit) {
        const is_last = lines.count + 1 == limit;
        if (is_last) {
            lines.items[lines.count] = try fit_text.fitText(font, rest, max_width, &lines.last_line_buffer);
            lines.count += 1;
            return;
        }
        const end = try firstLineEnd(font, rest, max_width);
        lines.items[lines.count] = std.mem.trimEnd(u8, rest[0..end], " ");
        lines.count += 1;
        rest = std.mem.trimStart(u8, rest[end..], " ");
    }
}

/// How many bytes of `text` go on its first line of `max_width` pixels:
/// up to the last space that still fits, else as many characters as fit
/// (at least one, so wrapping always moves on).
pub fn firstLineEnd(font: *Font, text: []const u8, max_width: u32) !usize {
    if (try font.measure(text) <= max_width) return text.len;
    var best_space: ?usize = null;
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        if (text[index] != ' ') continue;
        if (try font.measure(text[0..index]) > max_width) break;
        best_space = index;
    }
    if (best_space) |space| {
        if (space > 0) return space;
    }
    return longestFittingPrefix(font, text, max_width);
}

// The longest prefix cut at a character boundary that fits; at least one
// character.
fn longestFittingPrefix(font: *Font, text: []const u8, max_width: u32) !usize {
    var fitting = nextBoundary(text, 0);
    var candidate = fitting;
    while (candidate < text.len) {
        candidate = nextBoundary(text, candidate);
        if (try font.measure(text[0..candidate]) > max_width) break;
        fitting = candidate;
    }
    return fitting;
}

// The start of the character after the one at `index`.
fn nextBoundary(text: []const u8, index: usize) usize {
    var position = index + 1;
    while (position < text.len and text[position] & 0xc0 == 0x80) position += 1;
    return position;
}

const test_pixel_size = 16;

fn openTestFont() !struct { library: font_face.FontLibrary, font: *Font } {
    const library = try font_face.FontLibrary.init();
    errdefer library.deinit();
    const font = try Font.open(std.testing.allocator, library, defaults.ui_font_family, test_pixel_size);
    return .{ .library = library, .font = font };
}

test "short text is one line" {
    const opened = try openTestFont();
    defer opened.library.deinit();
    defer opened.font.close();
    var lines = Lines{};
    try wrap(opened.font, "Hello", 1000, 2, &lines);
    try std.testing.expectEqual(@as(usize, 1), lines.count);
    try std.testing.expectEqualStrings("Hello", lines.slice()[0]);
}

test "long text breaks at a space and the last line is elided" {
    const opened = try openTestFont();
    defer opened.library.deinit();
    defer opened.font.close();
    const width = try opened.font.measure("alpha beta");
    var lines = Lines{};
    try wrap(opened.font, "alpha beta gamma delta epsilon zeta", width, 2, &lines);
    try std.testing.expectEqual(@as(usize, 2), lines.count);
    try std.testing.expectEqualStrings("alpha beta", lines.slice()[0]);
    try std.testing.expect(std.mem.endsWith(u8, lines.slice()[1], fit_text.ellipsis));
    try std.testing.expect(try opened.font.measure(lines.slice()[1]) <= width);
}

test "a word wider than the line is cut, never stuck" {
    const opened = try openTestFont();
    defer opened.library.deinit();
    defer opened.font.close();
    const end = try firstLineEnd(opened.font, "abcdefghijklmnop", 1);
    try std.testing.expectEqual(@as(usize, 1), end);
}
