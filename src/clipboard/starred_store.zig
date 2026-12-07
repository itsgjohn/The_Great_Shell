// SPDX-License-Identifier: GPL-3.0-or-later
//! Keeps the starred clipboard entries across restarts, in
//! `$XDG_STATE_HOME/ryoku/clipboard/` (else `~/.local/state/...`): one file
//! per entry, named by its content hash, and an `index` file listing them
//! newest first as `<kind> <hash>`. Every file is written to a temporary name
//! and renamed, so a crash never leaves half a file. Unstarred entries are
//! never written.

const std = @import("std");
const Kind = @import("mime.zig").Kind;
const history_module = @import("history.zig");
const History = history_module.History;
const Entry = history_module.Entry;

const index_file_name = "index";
const temporary_suffix = ".tmp";
/// Longest index file read; far more than any real list of stars.
const max_index_bytes = 1024 * 1024;
/// Longest entry file read: the largest `max_entry_bytes` the config allows.
pub const max_entry_file_bytes = 64 * 1024 * 1024;
/// An entry file name: a 64-bit hash in hex.
const hash_name_length = 16;

/// The folder for `state_home` (else `home`), written into `buffer`; null
/// when neither is set or the path does not fit.
pub fn directoryPath(buffer: []u8, state_home: ?[]const u8, home: ?[]const u8) ?[]const u8 {
    if (state_home) |base| {
        if (base.len > 0) return std.fmt.bufPrint(buffer, "{s}/ryoku/clipboard", .{base}) catch null;
    }
    const home_dir = home orelse return null;
    if (home_dir.len == 0) return null;
    return std.fmt.bufPrint(buffer, "{s}/.local/state/ryoku/clipboard", .{home_dir}) catch null;
}

/// Writes the starred entries of `history` into `directory_path` and removes
/// files of entries that are no longer starred. `allocator` only holds the
/// index text and file names meanwhile.
pub fn save(io: std.Io, allocator: std.mem.Allocator, directory_path: []const u8, history: *const History) !void {
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, directory_path);
    var dir = try cwd.openDir(io, directory_path, .{ .iterate = true });
    defer dir.close(io);

    var index_text: std.Io.Writer.Allocating = .init(allocator);
    defer index_text.deinit();
    for (history.entries.items) |*entry| {
        if (!entry.starred) continue;
        var name_buffer: [hash_name_length]u8 = undefined;
        const name = hashName(&name_buffer, entry);
        // Named by content, so an existing file already holds these bytes.
        dir.access(io, name, .{}) catch try writeAtomically(io, allocator, dir, name, entry.bytes);
        try index_text.writer.print("{s} {s}\n", .{ @tagName(entry.kind), name });
    }
    try writeAtomically(io, allocator, dir, index_file_name, index_text.written());
    try removeUnlisted(io, allocator, dir, history);
}

/// Adds the entries saved in `directory_path` to `history`, starred, in
/// their saved order. A missing folder or index means no stars; an entry
/// whose file is missing or changed is left out.
pub fn load(io: std.Io, allocator: std.mem.Allocator, directory_path: []const u8, history: *History) !void {
    var dir = std.Io.Dir.cwd().openDir(io, directory_path, .{}) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer dir.close(io);
    const index_text = dir.readFileAlloc(io, index_file_name, allocator, .limited(max_index_bytes)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer allocator.free(index_text);

    var lines: std.ArrayList([]const u8) = .empty;
    defer lines.deinit(allocator);
    var line_iterator = std.mem.tokenizeScalar(u8, index_text, '\n');
    while (line_iterator.next()) |line| try lines.append(allocator, line);
    // Added oldest first, so the newest ends up at the front.
    var index = lines.items.len;
    while (index > 0) {
        index -= 1;
        try loadEntry(io, dir, lines.items[index], history);
    }
}

fn loadEntry(io: std.Io, dir: std.Io.Dir, line: []const u8, history: *History) !void {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    const kind = std.meta.stringToEnum(Kind, words.next() orelse return) orelse return;
    const name = words.next() orelse return;
    if (name.len != hash_name_length) return;
    const bytes = dir.readFileAlloc(io, name, history.allocator, .limited(max_entry_file_bytes)) catch |err| {
        std.log.warn("clipboard: cannot read starred entry {s}: {s}", .{ name, @errorName(err) });
        return;
    };
    var entry = Entry{ .kind = kind, .bytes = bytes };
    var name_buffer: [hash_name_length]u8 = undefined;
    if (!std.mem.eql(u8, hashName(&name_buffer, &entry), name)) {
        history.allocator.free(bytes);
        return;
    }
    try history.addOwned(kind, bytes);
    if (!history.get(0).?.starred) _ = history.toggleStar(0);
}

fn hashName(buffer: *[hash_name_length]u8, entry: *const Entry) []const u8 {
    return std.fmt.bufPrint(buffer, "{x:0>16}", .{entry.contentHash()}) catch unreachable;
}

fn writeAtomically(io: std.Io, allocator: std.mem.Allocator, dir: std.Io.Dir, name: []const u8, data: []const u8) !void {
    const temporary_name = try std.fmt.allocPrint(allocator, "{s}{s}", .{ name, temporary_suffix });
    defer allocator.free(temporary_name);
    try dir.writeFile(io, .{ .sub_path = temporary_name, .data = data });
    try std.Io.Dir.rename(dir, temporary_name, dir, name, io);
}

// Deletes entry files that no starred entry names any more.
fn removeUnlisted(io: std.Io, allocator: std.mem.Allocator, dir: std.Io.Dir, history: *const History) !void {
    var stale: std.ArrayList([]u8) = .empty;
    defer {
        for (stale.items) |name| allocator.free(name);
        stale.deinit(allocator);
    }
    var iterator = dir.iterate();
    while (try iterator.next(io)) |item| {
        if (item.kind != .file or std.mem.eql(u8, item.name, index_file_name)) continue;
        if (isStarredName(history, item.name)) continue;
        const copy = try allocator.dupe(u8, item.name);
        stale.append(allocator, copy) catch |err| {
            allocator.free(copy);
            return err;
        };
    }
    for (stale.items) |name| try dir.deleteFile(io, name);
}

fn isStarredName(history: *const History, name: []const u8) bool {
    for (history.entries.items) |*entry| {
        if (!entry.starred) continue;
        var name_buffer: [hash_name_length]u8 = undefined;
        if (std.mem.eql(u8, hashName(&name_buffer, entry), name)) return true;
    }
    return false;
}

const testing = std.testing;

fn tempPath(buffer: []u8, tmp: *const std.testing.TmpDir) ![]const u8 {
    return std.fmt.bufPrint(buffer, ".zig-cache/tmp/{s}/state/ryoku/clipboard", .{tmp.sub_path});
}

fn countFiles(path: []const u8) !usize {
    var dir = try std.Io.Dir.cwd().openDir(testing.io, path, .{ .iterate = true });
    defer dir.close(testing.io);
    var iterator = dir.iterate();
    var total: usize = 0;
    while (try iterator.next(testing.io)) |_| total += 1;
    return total;
}

test "the folder follows XDG_STATE_HOME, else HOME" {
    var buffer: [128]u8 = undefined;
    try testing.expectEqualStrings("/s/ryoku/clipboard", directoryPath(&buffer, "/s", "/h").?);
    try testing.expectEqualStrings("/h/.local/state/ryoku/clipboard", directoryPath(&buffer, "", "/h").?);
    try testing.expectEqual(@as(?[]const u8, null), directoryPath(&buffer, null, null));
}

test "starred entries come back in order, unstarred ones do not" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tempPath(&path_buffer, &tmp);

    var history = History.init(testing.allocator, 10);
    defer history.deinit();
    try history.add(.text, "first star");
    try history.add(.image, "png bytes");
    try history.add(.text, "plain");
    _ = history.toggleStar(1);
    _ = history.toggleStar(2);
    try save(testing.io, testing.allocator, path, &history);

    var loaded = History.init(testing.allocator, 10);
    defer loaded.deinit();
    try load(testing.io, testing.allocator, path, &loaded);
    try testing.expectEqual(@as(usize, 2), loaded.count());
    try testing.expectEqualStrings("png bytes", loaded.get(0).?.bytes);
    try testing.expectEqual(Kind.image, loaded.get(0).?.kind);
    try testing.expectEqualStrings("first star", loaded.get(1).?.bytes);
    try testing.expect(loaded.get(0).?.starred and loaded.get(1).?.starred);
}

test "unstarring removes the entry's file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tempPath(&path_buffer, &tmp);

    var history = History.init(testing.allocator, 10);
    defer history.deinit();
    try history.add(.text, "a");
    try history.add(.text, "b");
    _ = history.toggleStar(0);
    _ = history.toggleStar(1);
    try save(testing.io, testing.allocator, path, &history);
    try testing.expectEqual(@as(usize, 3), try countFiles(path));
    _ = history.toggleStar(0);
    try save(testing.io, testing.allocator, path, &history);
    try testing.expectEqual(@as(usize, 2), try countFiles(path));
}

test "a missing folder loads nothing" {
    var history = History.init(testing.allocator, 10);
    defer history.deinit();
    try load(testing.io, testing.allocator, ".zig-cache/tmp/no-such-clipboard-state", &history);
    try testing.expectEqual(@as(usize, 0), history.count());
}
