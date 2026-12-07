// SPDX-License-Identifier: GPL-3.0-or-later
//! The clipboard history: entries newest first, a copy that is already
//! there moves to the front, and only unstarred entries count toward the
//! size limit. Starred entries survive `clear` and overflow. Plain data, no
//! Wayland, so every rule is tested here.

const std = @import("std");
const Kind = @import("mime.zig").Kind;

/// Characters a text preview keeps, as upstream.
pub const preview_chars = 200;

/// One remembered selection.
pub const Entry = struct {
    kind: Kind,
    /// The data as read, owned by the history.
    bytes: []u8,
    starred: bool = false,

    /// A short name for the content, used for the persisted file names.
    pub fn contentHash(self: *const Entry) u64 {
        return std.hash.Wyhash.hash(0, self.bytes);
    }
};

/// The entries, newest first.
pub const History = struct {
    allocator: std.mem.Allocator,
    entries: std.ArrayList(Entry) = .empty,
    /// Most unstarred entries kept.
    max_entries: usize,

    /// An empty history; `allocator` owns every entry's bytes.
    pub fn init(allocator: std.mem.Allocator, max_entries: usize) History {
        return .{ .allocator = allocator, .max_entries = max_entries };
    }

    /// Frees every entry.
    pub fn deinit(self: *History) void {
        for (self.entries.items) |entry| self.allocator.free(entry.bytes);
        self.entries.deinit(self.allocator);
    }

    /// Puts `bytes` at the front, taking ownership (they must come from the
    /// history's allocator). An equal entry moves to the front instead and
    /// keeps its star; `bytes` is then freed.
    pub fn addOwned(self: *History, kind: Kind, bytes: []u8) !void {
        if (self.find(kind, bytes)) |index| {
            self.allocator.free(bytes);
            self.moveToFront(index);
            return;
        }
        errdefer self.allocator.free(bytes);
        try self.entries.insert(self.allocator, 0, .{ .kind = kind, .bytes = bytes });
        self.trim();
    }

    /// Like `addOwned`, but copies `bytes`.
    pub fn add(self: *History, kind: Kind, bytes: []const u8) !void {
        const copy = try self.allocator.dupe(u8, bytes);
        try self.addOwned(kind, copy);
    }

    /// Number of entries.
    pub fn count(self: *const History) usize {
        return self.entries.items.len;
    }

    /// The entry at `index` (0 is the newest), or null.
    pub fn get(self: *const History, index: usize) ?*const Entry {
        if (index >= self.entries.items.len) return null;
        return &self.entries.items[index];
    }

    /// Moves the entry at `index` to the front, as when it is copied again.
    pub fn moveToFront(self: *History, index: usize) void {
        if (index == 0 or index >= self.entries.items.len) return;
        const entry = self.entries.orderedRemove(index);
        // Cannot fail: an item was just removed, so the capacity is there.
        self.entries.insertAssumeCapacity(0, entry);
    }

    /// Removes the entry at `index`, starred or not. False when out of range.
    pub fn remove(self: *History, index: usize) bool {
        if (index >= self.entries.items.len) return false;
        const entry = self.entries.orderedRemove(index);
        self.allocator.free(entry.bytes);
        return true;
    }

    /// Stars or unstars the entry at `index`. False when out of range.
    pub fn toggleStar(self: *History, index: usize) bool {
        if (index >= self.entries.items.len) return false;
        const entry = &self.entries.items[index];
        entry.starred = !entry.starred;
        // An unstarred entry counts again and may overflow.
        self.trim();
        return true;
    }

    /// Removes every unstarred entry.
    pub fn clear(self: *History) void {
        var index: usize = 0;
        while (index < self.entries.items.len) {
            if (self.entries.items[index].starred) {
                index += 1;
                continue;
            }
            _ = self.remove(index);
        }
    }

    /// Changes the limit and drops what no longer fits.
    pub fn setMaxEntries(self: *History, max_entries: usize) void {
        self.max_entries = max_entries;
        self.trim();
    }

    /// True when at least one entry is starred.
    pub fn hasStarred(self: *const History) bool {
        for (self.entries.items) |entry| {
            if (entry.starred) return true;
        }
        return false;
    }

    fn find(self: *const History, kind: Kind, bytes: []const u8) ?usize {
        for (self.entries.items, 0..) |entry, index| {
            if (entry.kind == kind and std.mem.eql(u8, entry.bytes, bytes)) return index;
        }
        return null;
    }

    // Drops the oldest unstarred entries until at most `max_entries` remain.
    fn trim(self: *History) void {
        var unstarred: usize = 0;
        for (self.entries.items) |entry| {
            if (!entry.starred) unstarred += 1;
        }
        var index = self.entries.items.len;
        while (unstarred > self.max_entries and index > 0) {
            index -= 1;
            if (self.entries.items[index].starred) continue;
            _ = self.remove(index);
            unstarred -= 1;
        }
    }
};

/// A one-line preview of `entry` written into `buffer`: text up to
/// `max_chars` characters with line breaks and tabs as spaces, or the size
/// of an image.
pub fn preview(entry: *const Entry, buffer: []u8, max_chars: usize) []const u8 {
    if (entry.kind == .image) {
        return std.fmt.bufPrint(buffer, "image {d}B", .{entry.bytes.len}) catch "image";
    }
    const text = std.mem.trim(u8, entry.bytes, " \t\r\n");
    var length: usize = 0;
    var chars: usize = 0;
    var view = std.unicode.Utf8View.init(text) catch return asciiPreview(text, buffer, max_chars);
    var iterator = view.iterator();
    while (iterator.nextCodepointSlice()) |slice| {
        if (chars == max_chars or length + slice.len > buffer.len) break;
        if (slice.len == 1 and std.ascii.isControl(slice[0])) {
            buffer[length] = ' ';
        } else {
            @memcpy(buffer[length..][0..slice.len], slice);
        }
        length += slice.len;
        chars += 1;
    }
    return buffer[0..length];
}

// Text that is not valid UTF-8 shows its printable ASCII bytes only.
fn asciiPreview(text: []const u8, buffer: []u8, max_chars: usize) []const u8 {
    const length = @min(text.len, max_chars, buffer.len);
    for (text[0..length], buffer[0..length]) |byte, *out| {
        out.* = if (std.ascii.isPrint(byte)) byte else ' ';
    }
    return buffer[0..length];
}

const testing = std.testing;

fn expectTexts(history: *const History, expected: []const []const u8) !void {
    try testing.expectEqual(expected.len, history.count());
    for (expected, 0..) |text, index| try testing.expectEqualStrings(text, history.get(index).?.bytes);
}

test "newest first and a duplicate moves to the front" {
    var history = History.init(testing.allocator, 10);
    defer history.deinit();
    try history.add(.text, "a");
    try history.add(.text, "b");
    try history.add(.text, "a");
    try expectTexts(&history, &.{ "a", "b" });
}

test "the same bytes as text and image are two entries" {
    var history = History.init(testing.allocator, 10);
    defer history.deinit();
    try history.add(.text, "x");
    try history.add(.image, "x");
    try testing.expectEqual(@as(usize, 2), history.count());
}

test "overflow drops the oldest unstarred entry and keeps starred ones" {
    var history = History.init(testing.allocator, 2);
    defer history.deinit();
    try history.add(.text, "old");
    try testing.expect(history.toggleStar(0));
    try history.add(.text, "a");
    try history.add(.text, "b");
    try history.add(.text, "c");
    try expectTexts(&history, &.{ "c", "b", "old" });
    try testing.expect(history.get(2).?.starred);
}

test "unstarring can overflow" {
    var history = History.init(testing.allocator, 1);
    defer history.deinit();
    try history.add(.text, "a");
    _ = history.toggleStar(0);
    try history.add(.text, "b");
    _ = history.toggleStar(1);
    try expectTexts(&history, &.{"b"});
}

test "clear keeps starred entries" {
    var history = History.init(testing.allocator, 10);
    defer history.deinit();
    try history.add(.text, "a");
    try history.add(.text, "b");
    try history.add(.text, "c");
    _ = history.toggleStar(1);
    history.clear();
    try expectTexts(&history, &.{"b"});
    try testing.expect(history.hasStarred());
}

test "remove, move to front and a smaller limit" {
    var history = History.init(testing.allocator, 10);
    defer history.deinit();
    for ([_][]const u8{ "a", "b", "c", "d" }) |text| try history.add(.text, text);
    try testing.expect(history.remove(1));
    try testing.expect(!history.remove(9));
    history.moveToFront(2);
    try expectTexts(&history, &.{ "a", "d", "b" });
    history.setMaxEntries(1);
    try expectTexts(&history, &.{"a"});
}

test "previews are one line and cut to length" {
    var buffer: [64]u8 = undefined;
    var entry = Entry{ .kind = .text, .bytes = @constCast("  one\ntwo\tthree  ") };
    try testing.expectEqualStrings("one two three", preview(&entry, &buffer, preview_chars));
    try testing.expectEqualStrings("one", preview(&entry, &buffer, 3));
    entry.bytes = @constCast("héllo");
    try testing.expectEqualStrings("hé", preview(&entry, &buffer, 2));
    entry = .{ .kind = .image, .bytes = @constCast("1234") };
    try testing.expectEqualStrings("image 4B", preview(&entry, &buffer, preview_chars));
}
