// SPDX-License-Identifier: GPL-3.0-or-later
//! Cuts the byte stream from Mango's socket into lines. A stream socket may
//! split one line over several reads or deliver several lines in one read, so
//! the bytes are kept here until a `\n` shows up. The buffer is fixed, so
//! there is no heap use.

const std = @import("std");

/// Most bytes of one line (and of all pending lines) kept at once.
pub const line_capacity = 64 * 1024;

const newline = '\n';

/// Collects received bytes and hands out complete lines.
pub const LineSplitter = struct {
    buffer: [line_capacity]u8 = undefined,
    len: usize = 0,
    // Bytes at the front of `buffer` that belong to the line handed out last.
    // They are removed on the next call, so that line stays valid until then.
    handed_out: usize = 0,
    // True while the rest of an overlong line is being thrown away.
    discarding: bool = false,
    dropped_lines: usize = 0,

    /// Copies as many of `bytes` as fit and returns how many were taken. When
    /// it returns less than `bytes.len`, call `nextLine` until it returns
    /// null, then feed the rest.
    pub fn feed(self: *LineSplitter, bytes: []const u8) usize {
        self.removeHandedOut();
        const count = @min(bytes.len, self.buffer.len - self.len);
        @memcpy(self.buffer[self.len..][0..count], bytes[0..count]);
        self.len += count;
        return count;
    }

    /// The next complete line without its `\n`, or null when more bytes are
    /// needed. The slice is valid until the next `feed` or `nextLine` call.
    pub fn nextLine(self: *LineSplitter) ?[]const u8 {
        self.removeHandedOut();
        while (true) {
            const newline_at = std.mem.indexOfScalar(u8, self.buffer[0..self.len], newline);
            if (newline_at) |end| {
                if (self.discarding) {
                    self.discarding = false;
                    self.dropFront(end + 1);
                    continue;
                }
                self.handed_out = end + 1;
                return self.buffer[0..end];
            }
            if (self.discarding) {
                self.len = 0;
            } else if (self.len == self.buffer.len) {
                self.startDiscarding();
            }
            return null;
        }
    }

    /// How many overlong lines were dropped since the last call; the caller
    /// logs it once and the counter starts again.
    pub fn takeDroppedCount(self: *LineSplitter) usize {
        const count = self.dropped_lines;
        self.dropped_lines = 0;
        return count;
    }

    fn startDiscarding(self: *LineSplitter) void {
        self.discarding = true;
        self.dropped_lines += 1;
        self.len = 0;
    }

    fn removeHandedOut(self: *LineSplitter) void {
        self.dropFront(self.handed_out);
        self.handed_out = 0;
    }

    fn dropFront(self: *LineSplitter, count: usize) void {
        if (count == 0) return;
        std.mem.copyForwards(u8, self.buffer[0 .. self.len - count], self.buffer[count..self.len]);
        self.len -= count;
    }
};

test "a line split over two feeds comes out whole" {
    var splitter = LineSplitter{};
    _ = splitter.feed("{\"a\":");
    try std.testing.expect(splitter.nextLine() == null);
    _ = splitter.feed("1}\n");
    try std.testing.expectEqualStrings("{\"a\":1}", splitter.nextLine().?);
    try std.testing.expect(splitter.nextLine() == null);
}

test "two lines in one feed come out in order" {
    var splitter = LineSplitter{};
    _ = splitter.feed("one\ntwo\nthr");
    try std.testing.expectEqualStrings("one", splitter.nextLine().?);
    try std.testing.expectEqualStrings("two", splitter.nextLine().?);
    try std.testing.expect(splitter.nextLine() == null);
    _ = splitter.feed("ee\n");
    try std.testing.expectEqualStrings("three", splitter.nextLine().?);
}

test "an overlong line is dropped and the next line survives" {
    var splitter = LineSplitter{};
    const filler: [line_capacity]u8 = @splat('x');
    try std.testing.expectEqual(line_capacity, splitter.feed(&filler));
    try std.testing.expect(splitter.nextLine() == null);
    // The rest of the overlong line, then a good line.
    _ = splitter.feed("yyy\nok\n");
    try std.testing.expectEqualStrings("ok", splitter.nextLine().?);
    try std.testing.expectEqual(@as(usize, 1), splitter.takeDroppedCount());
    try std.testing.expectEqual(@as(usize, 0), splitter.takeDroppedCount());
}
