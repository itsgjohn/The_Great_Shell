// SPDX-License-Identifier: GPL-3.0-or-later
//! The rows the launcher shows for a search text: a calculator answer first
//! when the text is arithmetic, then the best matching apps. Pure and
//! allocation-free; the rows are kept in fixed arrays.

const std = @import("std");
const fuzzy = @import("fuzzy.zig");
const catalog = @import("../settings/catalog.zig");
const calculator = @import("calculator.zig");
const usage_counts = @import("usage.zig");
const Entry = @import("desktop_entry.zig").Entry;

/// Most rows ever shown: the upper limit of `[launcher] max_results` in the
/// settings catalog (a test below keeps the two equal).
pub const max_rows = 20;

/// What one row stands for.
pub const Row = union(enum) {
    /// The calculator answer.
    calc,
    /// The app at this index of the entry list.
    app: usize,
};

/// The rows for one search text.
pub const Results = struct {
    matches: [max_rows]fuzzy.Match = undefined,
    match_count: usize = 0,
    calc_bytes: [calculator.max_result_bytes]u8 = undefined,
    /// Length of the calculator answer; null when the text is not arithmetic.
    calc_len: ?usize = null,

    /// Ranks `entries` for `query` and keeps at most `max_results` rows in
    /// all, the calculator answer included.
    pub fn compute(
        self: *Results,
        entries: []const Entry,
        usage: *const usage_counts.Usage,
        query: []const u8,
        max_results: usize,
    ) void {
        const limit = @min(max_results, max_rows);
        self.calc_len = null;
        if (calculator.evaluate(query)) |value| {
            self.calc_len = calculator.format(&self.calc_bytes, value).len;
        } else |_| {}
        const app_limit = if (self.calc_len != null) limit -| 1 else limit;
        self.match_count = fuzzy.rank(entries, usage, query, self.matches[0..app_limit]).len;
    }

    /// The calculator answer (just the number), or null.
    pub fn calcText(self: *const Results) ?[]const u8 {
        const length = self.calc_len orelse return null;
        return self.calc_bytes[0..length];
    }

    /// How many rows there are.
    pub fn rowCount(self: *const Results) usize {
        const calc_rows: usize = if (self.calc_len != null) 1 else 0;
        return calc_rows + self.match_count;
    }

    /// What row `index` (below `rowCount`) stands for.
    pub fn row(self: *const Results, index: usize) Row {
        if (self.calc_len != null) {
            if (index == 0) return .calc;
            return .{ .app = self.matches[index - 1].index };
        }
        return .{ .app = self.matches[index].index };
    }
};

const testing = std.testing;

fn app(id: []const u8, name: []const u8) Entry {
    return .{ .id = id, .name = name, .exec = id };
}

const sample_entries = [_]Entry{
    app("files.desktop", "Files"),
    app("firefox.desktop", "Firefox"),
    app("term.desktop", "Terminal"),
};

test "a search ranks the matching apps" {
    var usage = usage_counts.Usage{};
    var results = Results{};
    results.compute(&sample_entries, &usage, "fire", 8);
    try testing.expectEqual(@as(usize, 1), results.rowCount());
    try testing.expectEqual(Row{ .app = 1 }, results.row(0));
    try testing.expect(results.calcText() == null);
}

test "arithmetic puts the answer first and counts it as a row" {
    var usage = usage_counts.Usage{};
    var results = Results{};
    results.compute(&sample_entries, &usage, "2+3*4", 8);
    try testing.expectEqualStrings("14", results.calcText().?);
    try testing.expectEqual(Row.calc, results.row(0));
    try testing.expectEqual(@as(usize, 1), results.rowCount());
}

test "the row limit holds, the answer included" {
    var usage = usage_counts.Usage{};
    var results = Results{};
    results.compute(&sample_entries, &usage, "", 2);
    try testing.expectEqual(@as(usize, 2), results.rowCount());
    results.compute(&sample_entries, &usage, "1+1", 1);
    try testing.expectEqual(@as(usize, 1), results.rowCount());
    try testing.expectEqual(Row.calc, results.row(0));
}

test "the most used app comes first for an empty search" {
    var usage = usage_counts.Usage{};
    defer usage.deinit(testing.allocator);
    try usage.increment(testing.allocator, "term.desktop");
    var results = Results{};
    results.compute(&sample_entries, &usage, "", 8);
    try testing.expectEqual(Row{ .app = 2 }, results.row(0));
    try testing.expectEqual(Row{ .app = 0 }, results.row(1));
}

test "the row capacity matches the catalog's limit for max_results" {
    const setting = catalog.find("launcher", "max_results").?;
    try std.testing.expectEqual(@as(u32, max_rows), setting.kind.int.max);
}
