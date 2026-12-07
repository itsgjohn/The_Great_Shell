// SPDX-License-Identifier: GPL-3.0-or-later
//! The line protocol of polkit's `polkit-agent-helper-1`, which runs the PAM
//! conversation for the agent. The helper prints one line per PAM message:
//! `PAM_PROMPT_ECHO_OFF <text>` and `PAM_PROMPT_ECHO_ON <text>` wait for one
//! answer line on its stdin, `PAM_TEXT_INFO <text>` and `PAM_ERROR_MSG
//! <text>` are only shown, and a last `SUCCESS` or `FAILURE` gives the
//! verdict. The helper escapes each text with GLib's `g_strescape`, so
//! `unescape` turns it back (GLib's `g_strcompress`).

const std = @import("std");

/// What one helper line is about.
pub const LineKind = enum {
    /// A question whose answer is hidden (a password).
    prompt_hidden,
    /// A question whose answer may be shown (a user name).
    prompt_shown,
    /// A message to show, such as "Place your finger on the reader".
    info,
    /// An error to show, such as "Authentication failure".
    error_message,
    success,
    failure,
    /// Anything else; upstream shows it as information.
    other,
};

/// One parsed line. `text` is still escaped; pass it to `unescape`.
pub const Line = struct {
    kind: LineKind,
    text: []const u8 = "",
};

const prefixes = [_]struct { prefix: []const u8, kind: LineKind }{
    .{ .prefix = "PAM_PROMPT_ECHO_OFF ", .kind = .prompt_hidden },
    .{ .prefix = "PAM_PROMPT_ECHO_ON ", .kind = .prompt_shown },
    .{ .prefix = "PAM_TEXT_INFO ", .kind = .info },
    .{ .prefix = "PAM_ERROR_MSG ", .kind = .error_message },
};

/// Sorts one line (without its newline) by its prefix.
pub fn parseLine(line: []const u8) Line {
    if (std.mem.eql(u8, line, "SUCCESS")) return .{ .kind = .success };
    if (std.mem.eql(u8, line, "FAILURE")) return .{ .kind = .failure };
    for (prefixes) |entry| {
        if (std.mem.startsWith(u8, line, entry.prefix)) {
            return .{ .kind = entry.kind, .text = line[entry.prefix.len..] };
        }
    }
    return .{ .kind = .other, .text = line };
}

/// Undoes `g_strescape` on `text` into `out`: `\n`, `\t`, `\r`, `\b`, `\f`,
/// `\v`, `\\`, `\"` and octal `\NNN` become their bytes; any other escaped
/// byte stands for itself. The result is never longer than `text`; it is cut
/// when `out` is shorter. Returns the part of `out` written.
pub fn unescape(text: []const u8, out: []u8) []const u8 {
    var written: usize = 0;
    var index: usize = 0;
    while (index < text.len and written < out.len) {
        const byte = text[index];
        index += 1;
        if (byte != '\\' or index == text.len) {
            out[written] = byte;
            written += 1;
            continue;
        }
        const escaped = text[index];
        index += 1;
        if (isOctalDigit(escaped)) {
            out[written] = readOctal(text, &index, escaped);
        } else {
            out[written] = controlByte(escaped);
        }
        written += 1;
    }
    return out[0..written];
}

// The byte that `\<escaped>` stands for, other than octal.
fn controlByte(escaped: u8) u8 {
    return switch (escaped) {
        'n' => '\n',
        't' => '\t',
        'r' => '\r',
        'b' => 0x08,
        'f' => 0x0c,
        'v' => 0x0b,
        else => escaped,
    };
}

fn isOctalDigit(byte: u8) bool {
    return byte >= '0' and byte <= '7';
}

/// Most digits an octal escape has.
const max_octal_digits = 3;

// Reads up to three octal digits, the first already taken; moves `index`
// past the others. Wraps like GLib does for values above 255.
fn readOctal(text: []const u8, index: *usize, first: u8) u8 {
    var value: u32 = first - '0';
    var digits: usize = 1;
    while (digits < max_octal_digits and index.* < text.len and isOctalDigit(text[index.*])) {
        value = value * 8 + (text[index.*] - '0');
        index.* += 1;
        digits += 1;
    }
    return @truncate(value);
}

/// Longest line the helper may send; PAM messages are short.
pub const line_capacity = 2048;

/// Collects what the helper writes until whole lines can be read.
pub const LineBuffer = struct {
    bytes: [line_capacity]u8 = undefined,
    /// Where the next unread line starts.
    start: usize = 0,
    len: usize = 0,

    /// The room left for `fill`. Moves unread bytes to the front first, so
    /// lines returned by `nextLine` are no longer valid afterwards.
    pub fn freeSpace(self: *LineBuffer) []u8 {
        const unread = self.len - self.start;
        std.mem.copyForwards(u8, self.bytes[0..unread], self.bytes[self.start..self.len]);
        self.start = 0;
        self.len = unread;
        return self.bytes[self.len..];
    }

    /// Records that `count` bytes were written into `freeSpace`.
    pub fn filled(self: *LineBuffer, count: usize) void {
        self.len += count;
    }

    /// True when the buffer is full without a whole line, which only a
    /// broken helper causes.
    pub fn isStuck(self: *const LineBuffer) bool {
        return self.start == 0 and self.len == self.bytes.len and
            std.mem.indexOfScalar(u8, self.bytes[0..self.len], '\n') == null;
    }

    /// The next whole line without its newline, or null until one arrived.
    /// Valid until the next `freeSpace`.
    pub fn nextLine(self: *LineBuffer) ?[]const u8 {
        const unread = self.bytes[self.start..self.len];
        const end = std.mem.indexOfScalar(u8, unread, '\n') orelse return null;
        self.start += end + 1;
        return unread[0..end];
    }

    /// Forgets everything, for the next helper.
    pub fn reset(self: *LineBuffer) void {
        self.* = .{};
    }
};

const testing = std.testing;

test "lines are sorted by their prefix" {
    try testing.expectEqualDeep(Line{ .kind = .prompt_hidden, .text = "Password: " }, parseLine("PAM_PROMPT_ECHO_OFF Password: "));
    try testing.expectEqualDeep(Line{ .kind = .prompt_shown, .text = "Login:" }, parseLine("PAM_PROMPT_ECHO_ON Login:"));
    try testing.expectEqualDeep(Line{ .kind = .info, .text = "Swipe" }, parseLine("PAM_TEXT_INFO Swipe"));
    try testing.expectEqualDeep(Line{ .kind = .error_message, .text = "No" }, parseLine("PAM_ERROR_MSG No"));
    try testing.expectEqual(LineKind.success, parseLine("SUCCESS").kind);
    try testing.expectEqual(LineKind.failure, parseLine("FAILURE").kind);
    try testing.expectEqualDeep(Line{ .kind = .other, .text = "SUCCESSFUL" }, parseLine("SUCCESSFUL"));
}

test "unescape reverses g_strescape" {
    var out: [64]u8 = undefined;
    try testing.expectEqualStrings("plain", unescape("plain", &out));
    try testing.expectEqualStrings("a\nb\tc\"d\\e", unescape("a\\nb\\tc\\\"d\\\\e", &out));
    try testing.expectEqualStrings("\x08\x0c\x0b\r", unescape("\\b\\f\\v\\r", &out));
    // UTF-8 bytes come octal-escaped: "é" is \303\251.
    try testing.expectEqualStrings("caf\xc3\xa9", unescape("caf\\303\\251", &out));
    try testing.expectEqualStrings("\x01" ++ "9", unescape("\\0019", &out));
    try testing.expectEqualStrings("q", unescape("\\q", &out));
    // A lone backslash at the end stays.
    try testing.expectEqualStrings("end\\", unescape("end\\", &out));
}

test "unescape cuts to the output buffer" {
    var out: [3]u8 = undefined;
    try testing.expectEqualStrings("abc", unescape("abcdef", &out));
}

test "the line buffer hands out whole lines across reads" {
    var buffer = LineBuffer{};
    const first = "PAM_PROMPT_ECHO_OFF Pass";
    @memcpy(buffer.freeSpace()[0..first.len], first);
    buffer.filled(first.len);
    try testing.expect(buffer.nextLine() == null);
    const second = "word: \nSUCCESS\nFAI";
    @memcpy(buffer.freeSpace()[0..second.len], second);
    buffer.filled(second.len);
    try testing.expectEqualStrings("PAM_PROMPT_ECHO_OFF Password: ", buffer.nextLine().?);
    try testing.expectEqualStrings("SUCCESS", buffer.nextLine().?);
    try testing.expect(buffer.nextLine() == null);
    // The unread "FAI" moves to the front.
    try testing.expectEqual(line_capacity - 3, buffer.freeSpace().len);
}

test "a full buffer without a newline is stuck" {
    var buffer = LineBuffer{};
    const space = buffer.freeSpace();
    @memset(space, 'x');
    buffer.filled(space.len);
    try testing.expect(buffer.isStuck());
    buffer.reset();
    try testing.expect(!buffer.isStuck());
}
