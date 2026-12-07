// SPDX-License-Identifier: GPL-3.0-or-later
//! How often each app was launched, kept in a small text file with one
//! `count<TAB>desktop-id` line per app. The launcher ranks used apps higher.

const std = @import("std");

/// Largest usage file read, in bytes; a bigger file is ignored.
const max_file_bytes = 256 * 1024;
/// Most apps kept, so a damaged file cannot grow memory without bound.
const max_apps = 4096;

/// File name inside the `ryoku` state folder.
pub const file_name = "launcher-usage";

/// Launch counts by desktop id. Keys are copied; `deinit` frees them. Every
/// method that allocates takes the allocator, which must be the same one
/// each time.
pub const Usage = struct {
    counts: std.StringHashMapUnmanaged(u32) = .empty,

    /// Frees the ids and the table.
    pub fn deinit(self: *Usage, allocator: std.mem.Allocator) void {
        var keys = self.counts.keyIterator();
        while (keys.next()) |key| allocator.free(key.*);
        self.counts.deinit(allocator);
    }

    /// How many times `id` was launched; 0 when never.
    pub fn count(self: *const Usage, id: []const u8) u32 {
        return self.counts.get(id) orelse 0;
    }

    /// Records one more launch of `id`.
    pub fn increment(self: *Usage, allocator: std.mem.Allocator, id: []const u8) std.mem.Allocator.Error!void {
        try self.add(allocator, id, 1);
    }

    fn add(self: *Usage, allocator: std.mem.Allocator, id: []const u8, amount: u32) std.mem.Allocator.Error!void {
        if (self.counts.getPtr(id)) |existing| {
            existing.* +|= amount;
            return;
        }
        if (self.counts.count() >= max_apps) return;
        const key = try allocator.dupe(u8, id);
        errdefer allocator.free(key);
        try self.counts.put(allocator, key, amount);
    }

    /// Reads `text` (the file's content) into a new `Usage`. Lines that are
    /// not `count<TAB>id` are skipped, so a damaged file loses only them.
    pub fn parse(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error!Usage {
        var usage = Usage{};
        errdefer usage.deinit(allocator);
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            const tab = std.mem.indexOfScalar(u8, line, '\t') orelse continue;
            const amount = std.fmt.parseInt(u32, line[0..tab], 10) catch continue;
            const id = std.mem.trim(u8, line[tab + 1 ..], " \r");
            if (id.len == 0) continue;
            try usage.add(allocator, id, amount);
        }
        return usage;
    }

    /// The file text: most used first, then by id, so equal data always
    /// gives equal text. The caller frees the result with `allocator`.
    pub fn serialize(self: *const Usage, allocator: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        const Row = struct { id: []const u8, amount: u32 };
        const rows = try allocator.alloc(Row, self.counts.count());
        defer allocator.free(rows);
        var iterator = self.counts.iterator();
        var index: usize = 0;
        while (iterator.next()) |item| : (index += 1) rows[index] = .{ .id = item.key_ptr.*, .amount = item.value_ptr.* };
        std.mem.sort(Row, rows, {}, struct {
            fn lessThan(_: void, a: Row, b: Row) bool {
                if (a.amount != b.amount) return a.amount > b.amount;
                return std.mem.lessThan(u8, a.id, b.id);
            }
        }.lessThan);

        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        for (rows) |row| {
            const line = try std.fmt.allocPrint(allocator, "{d}\t{s}\n", .{ row.amount, row.id });
            defer allocator.free(line);
            try out.appendSlice(allocator, line);
        }
        return out.toOwnedSlice(allocator);
    }
};

/// Where the usage file lives: `$XDG_STATE_HOME/ryoku/launcher-usage`, else
/// `$HOME/.local/state/ryoku/launcher-usage`. Written into `buffer`; null
/// when neither variable is set or the path does not fit.
pub fn filePath(buffer: []u8, state_home: ?[]const u8, home: ?[]const u8) ?[]const u8 {
    if (state_home) |base| {
        if (base.len > 0) return std.fmt.bufPrint(buffer, "{s}/ryoku/{s}", .{ base, file_name }) catch null;
    }
    const home_dir = home orelse return null;
    if (home_dir.len == 0) return null;
    return std.fmt.bufPrint(buffer, "{s}/.local/state/ryoku/{s}", .{ home_dir, file_name }) catch null;
}

/// Reads the usage file at `path`. A missing or unreadable file is an empty
/// `Usage`: usage is a nicety, never a reason to fail.
pub fn load(allocator: std.mem.Allocator, io: std.Io, path: []const u8) std.mem.Allocator.Error!Usage {
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_file_bytes)) catch return Usage{};
    defer allocator.free(text);
    return Usage.parse(allocator, text);
}

/// Writes the usage to `path` through a temporary file and a rename, so a
/// crash never leaves half a file. Creates the folder when needed.
pub fn save(usage: *const Usage, allocator: std.mem.Allocator, io: std.Io, path: []const u8) !void {
    const text = try usage.serialize(allocator);
    defer allocator.free(text);
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |folder| try cwd.createDirPath(io, folder);
    const temporary_path = try std.fmt.allocPrint(allocator, "{s}.tmp", .{path});
    defer allocator.free(temporary_path);
    try cwd.writeFile(io, .{ .sub_path = temporary_path, .data = text });
    try std.Io.Dir.rename(cwd, temporary_path, cwd, path, io);
}

test "counts add up and unknown ids are zero" {
    var usage = Usage{};
    defer usage.deinit(std.testing.allocator);
    try usage.increment(std.testing.allocator, "a.desktop");
    try usage.increment(std.testing.allocator, "a.desktop");
    try usage.increment(std.testing.allocator, "b.desktop");
    try std.testing.expectEqual(@as(u32, 2), usage.count("a.desktop"));
    try std.testing.expectEqual(@as(u32, 1), usage.count("b.desktop"));
    try std.testing.expectEqual(@as(u32, 0), usage.count("c.desktop"));
}

test "text round trips and is sorted by use" {
    var usage = try Usage.parse(std.testing.allocator, "1\tb.desktop\n5\ta.desktop\n1\tc.desktop\n");
    defer usage.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 5), usage.count("a.desktop"));
    const text = try usage.serialize(std.testing.allocator);
    defer std.testing.allocator.free(text);
    try std.testing.expectEqualStrings("5\ta.desktop\n1\tb.desktop\n1\tc.desktop\n", text);
}

test "damaged lines are skipped" {
    var usage = try Usage.parse(std.testing.allocator, "junk\nx\ta.desktop\n3\t\n-1\tb.desktop\n2\tok.desktop\n\n");
    defer usage.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 1), usage.counts.count());
    try std.testing.expectEqual(@as(u32, 2), usage.count("ok.desktop"));
}

test "the path follows the state folder rules" {
    var buffer: [128]u8 = undefined;
    try std.testing.expectEqualStrings("/s/ryoku/launcher-usage", filePath(&buffer, "/s", "/home/u").?);
    try std.testing.expectEqualStrings("/home/u/.local/state/ryoku/launcher-usage", filePath(&buffer, null, "/home/u").?);
    try std.testing.expectEqualStrings("/home/u/.local/state/ryoku/launcher-usage", filePath(&buffer, "", "/home/u").?);
    try std.testing.expectEqual(@as(?[]const u8, null), filePath(&buffer, null, null));
    var tiny: [4]u8 = undefined;
    try std.testing.expectEqual(@as(?[]const u8, null), filePath(&tiny, "/s", null));
}

test "saving then loading gives the same counts, and a missing file is empty" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}/state/ryoku/launcher-usage", .{tmp.sub_path});

    var empty = try load(std.testing.allocator, std.testing.io, path);
    defer empty.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), empty.counts.count());

    var usage = Usage{};
    defer usage.deinit(std.testing.allocator);
    try usage.increment(std.testing.allocator, "a.desktop");
    try usage.increment(std.testing.allocator, "a.desktop");
    try save(&usage, std.testing.allocator, std.testing.io, path);

    var loaded = try load(std.testing.allocator, std.testing.io, path);
    defer loaded.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(u32, 2), loaded.count("a.desktop"));
}
