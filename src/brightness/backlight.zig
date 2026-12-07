// SPDX-License-Identifier: GPL-3.0-or-later
//! One backlight in sysfs (`/sys/class/backlight/<name>`): find it and read
//! its level. The folder is configurable so checks can use a fake one.

const std = @import("std");
const schema = @import("../config/schema.zig");

/// Room for the digits of a sysfs number and its newline.
const number_buffer_bytes = 32;
/// Room for a `<dir>/<name>/<file>` path.
const file_path_bytes = schema.max_path_length + schema.max_name_length + 32;

/// What the driver says: the level now and the largest level.
pub const Level = struct {
    raw: u32,
    max: u32,
};

/// One backlight, named by its folder.
pub const Backlight = struct {
    name: schema.Name,
    /// The backlight's own folder.
    path: schema.Path,

    /// Picks the backlight `osd.backlight` names, else the first one listed
    /// in `osd.backlight_dir` (by name, so the choice is stable). Null when
    /// there is none.
    pub fn find(io: std.Io, osd: *const schema.Osd) ?Backlight {
        const wanted = osd.backlight.slice();
        if (wanted.len > 0) return Backlight.at(osd.backlight_dir.slice(), wanted);
        const first = firstName(io, osd.backlight_dir.slice()) orelse return null;
        return Backlight.at(osd.backlight_dir.slice(), first.slice());
    }

    /// The backlight called `name` inside `directory`; null when the joined
    /// path does not fit.
    pub fn at(directory: []const u8, name: []const u8) ?Backlight {
        var buffer: [file_path_bytes]u8 = undefined;
        const joined = std.fmt.bufPrint(&buffer, "{s}/{s}", .{ directory, name }) catch return null;
        return .{
            .name = schema.Name.of(name) catch return null,
            .path = schema.Path.of(joined) catch return null,
        };
    }

    /// Reads the level and the range. Fails when a file is missing or does
    /// not hold a number, which also happens for a moment while a file is
    /// being rewritten; the caller keeps what it had.
    pub fn readLevel(self: *const Backlight, io: std.Io) !Level {
        return .{
            .raw = try self.readNumber(io, "brightness"),
            .max = try self.readNumber(io, "max_brightness"),
        };
    }

    /// Writes `raw` straight into the brightness file; needs permission.
    pub fn writeRaw(self: *const Backlight, io: std.Io, raw: u32) !void {
        var path_buffer: [file_path_bytes]u8 = undefined;
        const path = try self.filePath(&path_buffer, "brightness");
        var text_buffer: [number_buffer_bytes]u8 = undefined;
        const text = try std.fmt.bufPrint(&text_buffer, "{d}\n", .{raw});
        // Not truncated first: the driver wants the whole number in one write.
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text, .flags = .{ .truncate = false } });
    }

    /// The path of `file_name` inside the backlight's folder, in `buffer`.
    pub fn filePath(self: *const Backlight, buffer: []u8, file_name: []const u8) ![]const u8 {
        return std.fmt.bufPrint(buffer, "{s}/{s}", .{ self.path.slice(), file_name });
    }

    fn readNumber(self: *const Backlight, io: std.Io, file_name: []const u8) !u32 {
        var path_buffer: [file_path_bytes]u8 = undefined;
        const path = try self.filePath(&path_buffer, file_name);
        var text_buffer: [number_buffer_bytes]u8 = undefined;
        const text = try std.Io.Dir.cwd().readFile(io, path, &text_buffer);
        return std.fmt.parseInt(u32, std.mem.trim(u8, text, " \n"), 10);
    }
};

// The alphabetically first entry of `directory`; directory order is
// unspecified, and the choice must not change between runs.
fn firstName(io: std.Io, directory: []const u8) ?schema.Name {
    var dir = std.Io.Dir.cwd().openDir(io, directory, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var best: ?schema.Name = null;
    var iterator = dir.iterate();
    while (iterator.next(io) catch return null) |entry| {
        const name = schema.Name.of(entry.name) catch continue;
        if (best == null or std.mem.lessThan(u8, entry.name, best.?.slice())) best = name;
    }
    return best;
}

fn writeFake(tmp: *std.testing.TmpDir, name: []const u8, raw: []const u8, max: []const u8) !void {
    try tmp.dir.createDirPath(std.testing.io, name);
    var path_buffer: [64]u8 = undefined;
    const raw_path = try std.fmt.bufPrint(&path_buffer, "{s}/brightness", .{name});
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = raw_path, .data = raw });
    const max_path = try std.fmt.bufPrint(&path_buffer, "{s}/max_brightness", .{name});
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = max_path, .data = max });
}

fn fakeOsd(tmp: *std.testing.TmpDir, buffer: []u8) !schema.Osd {
    var osd = schema.Osd{};
    const directory = try std.fmt.bufPrint(buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    osd.backlight_dir = try schema.Path.of(directory);
    return osd;
}

test "the first backlight by name is found and read" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFake(&tmp, "intel_backlight", "102\n", "255\n");
    try writeFake(&tmp, "acpi_video0", "7\n", "10\n");
    var buffer: [128]u8 = undefined;
    const osd = try fakeOsd(&tmp, &buffer);

    const backlight = Backlight.find(std.testing.io, &osd).?;

    try std.testing.expectEqualStrings("acpi_video0", backlight.name.slice());
    const level = try backlight.readLevel(std.testing.io);
    try std.testing.expectEqual(Level{ .raw = 7, .max = 10 }, level);
}

test "a named backlight wins over the first one" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFake(&tmp, "intel_backlight", "102\n", "255\n");
    try writeFake(&tmp, "acpi_video0", "7\n", "10\n");
    var buffer: [128]u8 = undefined;
    var osd = try fakeOsd(&tmp, &buffer);
    osd.backlight = try schema.Name.of("intel_backlight");

    const backlight = Backlight.find(std.testing.io, &osd).?;

    try std.testing.expectEqual(@as(u32, 102), (try backlight.readLevel(std.testing.io)).raw);
}

test "no backlight folder means no backlight" {
    var osd = schema.Osd{};
    osd.backlight_dir = try schema.Path.of(".zig-cache/tmp/no-such-backlights");
    try std.testing.expect(Backlight.find(std.testing.io, &osd) == null);
}

test "a file that is not a number is an error" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFake(&tmp, "panel", "", "255\n");
    var buffer: [128]u8 = undefined;
    const osd = try fakeOsd(&tmp, &buffer);
    const backlight = Backlight.find(std.testing.io, &osd).?;

    try std.testing.expectError(error.InvalidCharacter, backlight.readLevel(std.testing.io));
}

test "writing the raw value is read back" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeFake(&tmp, "panel", "200\n", "255\n");
    var buffer: [128]u8 = undefined;
    const osd = try fakeOsd(&tmp, &buffer);
    const backlight = Backlight.find(std.testing.io, &osd).?;

    try backlight.writeRaw(std.testing.io, 40);

    try std.testing.expectEqual(@as(u32, 40), (try backlight.readLevel(std.testing.io)).raw);
}
