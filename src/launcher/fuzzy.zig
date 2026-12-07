// SPDX-License-Identifier: GPL-3.0-or-later
//! Fuzzy matching and ranking of apps for the launcher. A query matches a
//! text when its letters appear in order (case ignored); runs of consecutive
//! letters and letters at the start of a word score higher.

const std = @import("std");
const desktop_entry = @import("desktop_entry.zig");
const usage_counts = @import("usage.zig");

const Entry = desktop_entry.Entry;

/// Points for each matched letter.
const letter_points = 16;
/// Extra points when a letter directly follows the previous matched one.
const consecutive_bonus = 12;
/// Extra points when a letter starts a word (or the whole text).
const word_start_bonus = 10;
/// Points lost for each skipped letter before a match, at most `max_gap_penalty`.
const gap_penalty = 1;
const max_gap_penalty = 6;

/// How much a match in each field counts; the name beats the generic name,
/// which beats keywords, which beat the comment.
const name_weight = 4;
const generic_name_weight = 3;
const keywords_weight = 2;
const comment_weight = 1;

/// One ranked result: an index into the entry list and why it ranked there.
pub const Match = struct {
    index: usize,
    score: i32,
    uses: u32,
};

/// Scores `query` against `text`, or null when the letters do not all appear
/// in order. An empty query matches everything with score 0.
pub fn score(query: []const u8, text: []const u8) ?i32 {
    if (query.len == 0) return 0;
    var total: i32 = 0;
    var query_index: usize = 0;
    var gap: i32 = 0;
    var previous_matched = false;
    for (text, 0..) |char, text_index| {
        if (std.ascii.toLower(char) != std.ascii.toLower(query[query_index])) {
            gap += 1;
            previous_matched = false;
            continue;
        }
        total += letter_points - @min(gap * gap_penalty, max_gap_penalty);
        if (previous_matched) total += consecutive_bonus;
        if (startsWord(text, text_index)) total += word_start_bonus;
        gap = 0;
        previous_matched = true;
        query_index += 1;
        if (query_index == query.len) return total;
    }
    return null;
}

fn startsWord(text: []const u8, index: usize) bool {
    if (index == 0) return true;
    return !std.ascii.isAlphanumeric(text[index - 1]);
}

/// The best weighted score of `query` over the fields of `entry`, or null
/// when no field matches.
pub fn scoreEntry(query: []const u8, entry: Entry) ?i32 {
    const fields = [_]struct { text: []const u8, weight: i32 }{
        .{ .text = entry.name, .weight = name_weight },
        .{ .text = entry.generic_name, .weight = generic_name_weight },
        .{ .text = entry.keywords, .weight = keywords_weight },
        .{ .text = entry.comment, .weight = comment_weight },
    };
    var best: ?i32 = null;
    for (fields) |field| {
        const field_score = score(query, field.text) orelse continue;
        const weighted = field_score * field.weight;
        if (best == null or weighted > best.?) best = weighted;
    }
    return best;
}

/// Fills `out` with the best matches for `query`, best first, and returns the
/// used part. Order: higher score, then more uses, then name (case ignored).
/// An empty query lists every app by uses, then name. Nothing is allocated;
/// `out.len` is the most results wanted.
pub fn rank(entries: []const Entry, usage: *const usage_counts.Usage, query: []const u8, out: []Match) []Match {
    var count: usize = 0;
    for (entries, 0..) |entry, index| {
        const entry_score = scoreEntry(query, entry) orelse continue;
        const candidate = Match{ .index = index, .score = entry_score, .uses = usage.count(entry.id) };
        count = insertSorted(entries, out, count, candidate);
    }
    return out[0..count];
}

/// Puts `candidate` into the sorted prefix `out[0..count]`, dropping the
/// worst when full. Returns the new count.
fn insertSorted(entries: []const Entry, out: []Match, count: usize, candidate: Match) usize {
    var position = count;
    while (position > 0 and isBetter(entries, candidate, out[position - 1])) position -= 1;
    if (position >= out.len) return count;
    const last = if (count < out.len) count else out.len - 1;
    var shift = last;
    while (shift > position) : (shift -= 1) out[shift] = out[shift - 1];
    out[position] = candidate;
    return if (count < out.len) count + 1 else count;
}

fn isBetter(entries: []const Entry, a: Match, b: Match) bool {
    if (a.score != b.score) return a.score > b.score;
    if (a.uses != b.uses) return a.uses > b.uses;
    return std.ascii.lessThanIgnoreCase(entries[a.index].name, entries[b.index].name);
}

fn app(id: []const u8, name: []const u8) Entry {
    return .{ .id = id, .name = name, .exec = id };
}

test "letters must appear in order, ignoring case" {
    try std.testing.expect(score("ffx", "Firefox") != null);
    try std.testing.expect(score("FIRE", "firefox") != null);
    try std.testing.expect(score("xf", "firefox") == null);
    try std.testing.expect(score("z", "firefox") == null);
    try std.testing.expectEqual(@as(?i32, 0), score("", "anything"));
}

test "consecutive letters and word starts score higher" {
    const consecutive = score("fire", "Firefox").?;
    const scattered = score("fire", "Fantastic Iron Redo Editor").?;
    try std.testing.expect(consecutive > scattered);
    const word_start = score("tm", "Text Manager").?;
    const middle = score("tm", "Atomic").?;
    try std.testing.expect(word_start > middle);
}

test "the name beats keywords, which beat the comment" {
    const by_name = Entry{ .id = "a", .name = "Terminal", .exec = "a" };
    const by_keywords = Entry{ .id = "b", .name = "Shell", .keywords = "terminal", .exec = "b" };
    const by_comment = Entry{ .id = "c", .name = "Shell", .comment = "terminal", .exec = "c" };
    const name_score = scoreEntry("terminal", by_name).?;
    const keywords_score = scoreEntry("terminal", by_keywords).?;
    const comment_score = scoreEntry("terminal", by_comment).?;
    try std.testing.expect(name_score > keywords_score);
    try std.testing.expect(keywords_score > comment_score);
    try std.testing.expectEqual(@as(?i32, null), scoreEntry("zzz", by_name));
}

test "ranking sorts by score and keeps only the requested number" {
    const entries = [_]Entry{ app("a", "Calendar"), app("b", "Calculator"), app("c", "Notes"), app("d", "Clock") };
    var usage = usage_counts.Usage{};
    var out: [2]Match = undefined;
    const ranked = rank(&entries, &usage, "cal", &out);
    try std.testing.expectEqual(@as(usize, 2), ranked.len);
    // "Calendar" and "Calculator" both match "cal" at the start; same
    // score, no uses, so the name decides.
    try std.testing.expectEqualStrings("Calculator", entries[ranked[0].index].name);
    try std.testing.expectEqualStrings("Calendar", entries[ranked[1].index].name);
}

test "ties go to the app used more" {
    const entries = [_]Entry{ app("a.desktop", "Alpha"), app("b.desktop", "Beta") };
    var usage = usage_counts.Usage{};
    defer usage.deinit(std.testing.allocator);
    try usage.increment(std.testing.allocator, "b.desktop");
    var out: [4]Match = undefined;
    const ranked = rank(&entries, &usage, "", &out);
    try std.testing.expectEqual(@as(usize, 2), ranked.len);
    try std.testing.expectEqualStrings("Beta", entries[ranked[0].index].name);
    try std.testing.expectEqual(@as(u32, 1), ranked[0].uses);
}

test "an empty query lists most used first, then alphabetical" {
    const entries = [_]Entry{ app("a", "zeta"), app("b", "Alpha"), app("c", "beta"), app("d", "Gamma") };
    var usage = usage_counts.Usage{};
    defer usage.deinit(std.testing.allocator);
    try usage.increment(std.testing.allocator, "d");
    try usage.increment(std.testing.allocator, "d");
    try usage.increment(std.testing.allocator, "a");
    var out: [8]Match = undefined;
    const ranked = rank(&entries, &usage, "", &out);
    const expected = [_][]const u8{ "Gamma", "zeta", "Alpha", "beta" };
    try std.testing.expectEqual(expected.len, ranked.len);
    for (expected, ranked) |name, match| try std.testing.expectEqualStrings(name, entries[match.index].name);
}

test "ranking with no room or no match gives nothing" {
    const entries = [_]Entry{app("a", "Alpha")};
    var usage = usage_counts.Usage{};
    var none: [0]Match = undefined;
    try std.testing.expectEqual(@as(usize, 0), rank(&entries, &usage, "", &none).len);
    var out: [3]Match = undefined;
    try std.testing.expectEqual(@as(usize, 0), rank(&entries, &usage, "zzz", &out).len);
}
