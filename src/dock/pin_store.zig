// SPDX-License-Identifier: GPL-3.0-or-later
//! The dock's pinned apps and the state file that keeps them. The file is
//! `$XDG_STATE_HOME/ryoku/dock-pins` (else `~/.local/state/...`), one desktop
//! id per line. Once it exists it wins over the `[dock] pinned` config list,
//! so pinning from the menu survives restarts without editing the config.

const std = @import("std");

const file_name = "dock-pins";
const temporary_suffix = ".tmp";
/// Longest pins file read; far more than anyone pins.
const max_file_bytes = 64 * 1024;

/// The pins file for `state_home` (else `home`), written into `buffer`; null
/// when neither is set or the path does not fit.
pub fn filePath(buffer: []u8, state_home: ?[]const u8, home: ?[]const u8) ?[]const u8 {
    if (state_home) |base| {
        if (base.len > 0) return std.fmt.bufPrint(buffer, "{s}/ryoku/{s}", .{ base, file_name }) catch null;
    }
    const home_dir = home orelse return null;
    if (home_dir.len == 0) return null;
    return std.fmt.bufPrint(buffer, "{s}/.local/state/ryoku/{s}", .{ home_dir, file_name }) catch null;
}

/// An ordered list of pinned desktop ids (without `.desktop`). It owns its
/// strings; free it with `deinit`.
pub const Pins = struct {
    allocator: std.mem.Allocator,
    ids: std.ArrayList([]u8) = .empty,

    /// An empty list.
    pub fn init(allocator: std.mem.Allocator) Pins {
        return .{ .allocator = allocator };
    }

    /// Frees the ids.
    pub fn deinit(self: *Pins) void {
        for (self.ids.items) |id| self.allocator.free(id);
        self.ids.deinit(self.allocator);
    }

    /// The pinned ids in order. Valid until the next change.
    pub fn slice(self: *const Pins) []const []u8 {
        return self.ids.items;
    }

    /// True when `id` is pinned.
    pub fn contains(self: *const Pins, id: []const u8) bool {
        return self.indexOf(id) != null;
    }

    /// Adds `id` at the end. Returns false when it was already pinned.
    pub fn pin(self: *Pins, id: []const u8) !bool {
        if (id.len == 0 or self.contains(id)) return false;
        const copy = try self.allocator.dupe(u8, id);
        errdefer self.allocator.free(copy);
        try self.ids.append(self.allocator, copy);
        return true;
    }

    /// Removes `id`. Returns false when it was not pinned.
    pub fn unpin(self: *Pins, id: []const u8) bool {
        const index = self.indexOf(id) orelse return false;
        self.allocator.free(self.ids.orderedRemove(index));
        return true;
    }

    fn indexOf(self: *const Pins, id: []const u8) ?usize {
        for (self.ids.items, 0..) |pinned, index| {
            if (std.mem.eql(u8, pinned, id)) return index;
        }
        return null;
    }
};

/// Reads the pins file at `path`. Null when the file does not exist (then the
/// config list applies). The caller frees the result with `deinit`.
pub fn load(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !?Pins {
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_file_bytes)) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer allocator.free(text);
    var pins = Pins.init(allocator);
    errdefer pins.deinit();
    var lines = std.mem.tokenizeAny(u8, text, "\r\n");
    while (lines.next()) |line| {
        _ = try pins.pin(std.mem.trim(u8, line, " \t"));
    }
    return pins;
}

/// Writes `pins` to `path` through a temporary file and a rename, so a crash
/// never leaves half a file.
pub fn save(io: std.Io, allocator: std.mem.Allocator, path: []const u8, pins: *const Pins) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |directory| try cwd.createDirPath(io, directory);
    var text: std.Io.Writer.Allocating = .init(allocator);
    defer text.deinit();
    for (pins.slice()) |id| try text.writer.print("{s}\n", .{id});
    const temporary_path = try std.fmt.allocPrint(allocator, "{s}{s}", .{ path, temporary_suffix });
    defer allocator.free(temporary_path);
    try cwd.writeFile(io, .{ .sub_path = temporary_path, .data = text.written() });
    try std.Io.Dir.rename(cwd, temporary_path, cwd, path, io);
}

const testing = std.testing;

fn tempFile(buffer: []u8, tmp: *const testing.TmpDir) ![]const u8 {
    return std.fmt.bufPrint(buffer, ".zig-cache/tmp/{s}/state/ryoku/{s}", .{ tmp.sub_path, file_name });
}

test "the file follows XDG_STATE_HOME, else HOME" {
    var buffer: [128]u8 = undefined;
    try testing.expectEqualStrings("/s/ryoku/dock-pins", filePath(&buffer, "/s", "/h").?);
    try testing.expectEqualStrings("/h/.local/state/ryoku/dock-pins", filePath(&buffer, "", "/h").?);
    try testing.expectEqual(@as(?[]const u8, null), filePath(&buffer, null, null));
}

test "pinning keeps order and refuses repeats" {
    var pins = Pins.init(testing.allocator);
    defer pins.deinit();
    try testing.expect(try pins.pin("foot"));
    try testing.expect(try pins.pin("firefox"));
    try testing.expect(!(try pins.pin("foot")));
    try testing.expect(!(try pins.pin("")));
    try testing.expectEqual(@as(usize, 2), pins.slice().len);
    try testing.expectEqualStrings("firefox", pins.slice()[1]);
    try testing.expect(pins.unpin("foot"));
    try testing.expect(!pins.unpin("foot"));
    try testing.expectEqualStrings("firefox", pins.slice()[0]);
}

test "pins survive a save and a load" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tempFile(&buffer, &tmp);

    var pins = Pins.init(testing.allocator);
    defer pins.deinit();
    _ = try pins.pin("foot");
    _ = try pins.pin("org.mozilla.firefox");
    try save(testing.io, testing.allocator, path, &pins);

    var loaded = (try load(testing.io, testing.allocator, path)).?;
    defer loaded.deinit();
    try testing.expectEqual(@as(usize, 2), loaded.slice().len);
    try testing.expectEqualStrings("foot", loaded.slice()[0]);
    try testing.expectEqualStrings("org.mozilla.firefox", loaded.slice()[1]);
}

test "an empty saved list loads as an empty list, not as no file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try tempFile(&buffer, &tmp);
    var pins = Pins.init(testing.allocator);
    defer pins.deinit();
    try save(testing.io, testing.allocator, path, &pins);
    var loaded = (try load(testing.io, testing.allocator, path)).?;
    defer loaded.deinit();
    try testing.expectEqual(@as(usize, 0), loaded.slice().len);
}

test "a missing file loads as null" {
    try testing.expectEqual(null, try load(testing.io, testing.allocator, ".zig-cache/tmp/no-such-dock-pins"));
}
