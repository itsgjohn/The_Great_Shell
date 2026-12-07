// SPDX-License-Identifier: GPL-3.0-or-later
//! What `wallpaper set` chose, kept across restarts: a picture per output,
//! or one for every output. Stored as `<output>\t<path>` lines in
//! `$XDG_STATE_HOME/ryoku/wallpaper` (else `$HOME/.local/state/...`), where
//! `*` stands for every output. Once an entry exists it wins over the
//! config's `[wallpaper] path`.

const std = @import("std");
const schema = @import("../config/schema.zig");

const Name = schema.Name;
const Path = schema.Path;

/// The entry that stands for every output.
pub const all_outputs = "*";
/// Most entries kept: one per output plus the `*` entry.
pub const max_entries = 16;

const app_dir_name = "ryoku";
const file_name = "wallpaper";
const home_state_dir = ".local/state";
const temporary_suffix = ".tmp";
const field_separator = '\t';
const max_file_bytes = 64 * 1024;

/// What the state path depends on.
pub const Environment = struct {
    state_home: ?[]const u8 = null,
    home: ?[]const u8 = null,
};

/// One chosen picture.
pub const Entry = struct {
    output: Name,
    path: Path,
};

/// The chosen pictures. Plain data, so it can be copied to the panel.
pub const Table = struct {
    entries: [max_entries]Entry = undefined,
    len: usize = 0,

    /// The picture for `output`: its own entry, else the `*` entry, else null.
    pub fn pathFor(self: *const Table, output: []const u8) ?[]const u8 {
        if (self.find(output)) |index| return self.entries[index].path.slice();
        const index = self.find(all_outputs) orelse return null;
        return self.entries[index].path.slice();
    }

    /// Chooses `path` for the one output `output`, replacing its entry.
    pub fn setOutput(self: *Table, output: []const u8, path: []const u8) error{ NameTooLong, PathTooLong, TableFull, BadPath }!void {
        if (std.mem.findAny(u8, path, "\t\r\n") != null) return error.BadPath;
        const entry = Entry{ .output = try Name.of(output), .path = try Path.of(path) };
        if (self.find(output)) |index| {
            self.entries[index] = entry;
            return;
        }
        if (self.len == max_entries) return error.TableFull;
        self.entries[self.len] = entry;
        self.len += 1;
    }

    /// Chooses `path` for every output, dropping the per-output entries.
    pub fn setAll(self: *Table, path: []const u8) error{ PathTooLong, BadPath }!void {
        var fresh = Table{};
        fresh.setOutput(all_outputs, path) catch |err| switch (err) {
            error.PathTooLong, error.BadPath => |known| return known,
            // The name is one character and the table is empty.
            error.NameTooLong, error.TableFull => unreachable,
        };
        self.* = fresh;
    }

    /// Reads state file text. Lines that do not parse are skipped, so a
    /// damaged file loses only its bad lines.
    pub fn parse(text: []const u8) Table {
        var table = Table{};
        var lines = std.mem.tokenizeAny(u8, text, "\r\n");
        while (lines.next()) |line| {
            const separator = std.mem.findScalar(u8, line, field_separator) orelse continue;
            const output = line[0..separator];
            const path = line[separator + 1 ..];
            if (output.len == 0 or path.len == 0) continue;
            table.setOutput(output, path) catch continue;
        }
        return table;
    }

    /// Writes the file text.
    pub fn write(self: *const Table, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        for (self.entries[0..self.len]) |*entry| {
            try writer.print("{s}{c}{s}\n", .{ entry.output.slice(), field_separator, entry.path.slice() });
        }
    }

    fn find(self: *const Table, output: []const u8) ?usize {
        for (self.entries[0..self.len], 0..) |*entry, index| {
            if (std.mem.eql(u8, entry.output.slice(), output)) return index;
        }
        return null;
    }
};

/// Writes the state file's path into `buffer`, or returns null when neither
/// variable is set.
pub fn resolvePath(buffer: []u8, environment: Environment) error{NoSpaceLeft}!?[]const u8 {
    if (nonEmpty(environment.state_home)) |base| {
        return try std.fmt.bufPrint(buffer, "{s}/{s}/{s}", .{ base, app_dir_name, file_name });
    }
    if (nonEmpty(environment.home)) |home| {
        return try std.fmt.bufPrint(buffer, "{s}/{s}/{s}/{s}", .{ home, home_state_dir, app_dir_name, file_name });
    }
    return null;
}

fn nonEmpty(value: ?[]const u8) ?[]const u8 {
    const text = value orelse return null;
    if (text.len == 0) return null;
    return text;
}

/// Reads the state file at `path`. A missing file is an empty table.
pub fn load(io: std.Io, allocator: std.mem.Allocator, path: []const u8) !Table {
    const text = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_file_bytes)) catch |err| switch (err) {
        error.FileNotFound => return .{},
        else => return err,
    };
    defer allocator.free(text);
    return Table.parse(text);
}

/// Writes `table` to `path` through a temporary file and a rename, so a
/// crash never leaves half a file.
pub fn save(io: std.Io, allocator: std.mem.Allocator, path: []const u8, table: *const Table) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |directory| try cwd.createDirPath(io, directory);
    var text: std.Io.Writer.Allocating = .init(allocator);
    defer text.deinit();
    try table.write(&text.writer);
    const temporary_path = try std.fmt.allocPrint(allocator, "{s}{s}", .{ path, temporary_suffix });
    defer allocator.free(temporary_path);
    try cwd.writeFile(io, .{ .sub_path = temporary_path, .data = text.written() });
    try std.Io.Dir.rename(cwd, temporary_path, cwd, path, io);
}

test "an output's own entry beats the entry for every output" {
    var table = Table{};
    try table.setAll("/pics/all.png");
    try table.setOutput("DP-1", "/pics/one.png");
    try std.testing.expectEqualStrings("/pics/one.png", table.pathFor("DP-1").?);
    try std.testing.expectEqualStrings("/pics/all.png", table.pathFor("DP-2").?);
}

test "setting every output drops the per-output entries" {
    var table = Table{};
    try table.setOutput("DP-1", "/pics/one.png");
    try table.setAll("/pics/all.png");
    try std.testing.expectEqual(@as(usize, 1), table.len);
    try std.testing.expectEqualStrings("/pics/all.png", table.pathFor("DP-1").?);
}

test "an empty table knows no picture" {
    const table = Table{};
    try std.testing.expect(table.pathFor("DP-1") == null);
}

test "a path with a tab or newline is refused" {
    var table = Table{};
    try std.testing.expectError(error.BadPath, table.setOutput("DP-1", "/a\tb.png"));
    try std.testing.expectError(error.BadPath, table.setAll("/a\nb.png"));
}

test "a full table refuses a new output but updates a known one" {
    var table = Table{};
    var name_buffer: [8]u8 = undefined;
    for (0..max_entries) |index| {
        const name = try std.fmt.bufPrint(&name_buffer, "O-{d}", .{index});
        try table.setOutput(name, "/a.png");
    }
    try std.testing.expectError(error.TableFull, table.setOutput("extra", "/a.png"));
    try table.setOutput("O-3", "/b.png");
    try std.testing.expectEqualStrings("/b.png", table.pathFor("O-3").?);
}

test "text round trips and bad lines are skipped" {
    var table = Table{};
    try table.setOutput("DP-1", "/pics/one.png");
    try table.setOutput(all_outputs, "/pics/all.png");
    var buffer: [256]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try table.write(&writer);
    try std.testing.expectEqualStrings("DP-1\t/pics/one.png\n*\t/pics/all.png\n", writer.buffered());

    const read = Table.parse("no separator\n\t/orphan.png\nHDMI-A-1\t\n" ++ "DP-1\t/pics/one.png\n");
    try std.testing.expectEqual(@as(usize, 1), read.len);
    try std.testing.expectEqualStrings("/pics/one.png", read.pathFor("DP-1").?);
}

test "the state path follows XDG_STATE_HOME, then HOME" {
    var buffer: [128]u8 = undefined;
    const first = try resolvePath(&buffer, .{ .state_home = "/state", .home = "/home/me" });
    try std.testing.expectEqualStrings("/state/ryoku/wallpaper", first.?);
    const second = try resolvePath(&buffer, .{ .state_home = "", .home = "/home/me" });
    try std.testing.expectEqualStrings("/home/me/.local/state/ryoku/wallpaper", second.?);
    try std.testing.expect((try resolvePath(&buffer, .{})) == null);
}

test "a saved table loads back, and a missing file is empty" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.fmt.bufPrint(&buffer, ".zig-cache/tmp/{s}/state/ryoku/wallpaper", .{tmp.sub_path});

    const empty = try load(std.testing.io, std.testing.allocator, path);
    try std.testing.expectEqual(@as(usize, 0), empty.len);

    var table = Table{};
    try table.setOutput("DP-1", "/pics/one.png");
    try save(std.testing.io, std.testing.allocator, path, &table);
    const loaded = try load(std.testing.io, std.testing.allocator, path);
    try std.testing.expectEqualStrings("/pics/one.png", loaded.pathFor("DP-1").?);
}
