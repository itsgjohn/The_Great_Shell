// SPDX-License-Identifier: GPL-3.0-or-later
//! The screenshot tool's saving: capture an output, encode the pixels as a
//! PNG and write it under the configured folder and file name. Copying and
//! notifying are the loop's job (see `screenshot_source.zig`), as they
//! reach into the clipboard and the notification server.

const std = @import("std");
const linux = std.os.linux;
const schema = @import("../config/schema.zig");
const Connection = @import("../wayland/connection.zig").Connection;
const screen_capture = @import("../wayland/screen_capture.zig");
const png_write = @import("../image/png_write.zig");
const save_path = @import("save_path.zig");
const selection = @import("selection.zig");

const log = std.log.scoped(.screenshot);

/// Most outputs the tool tells apart by name; more than any desk has.
const max_outputs = selection.max_outputs;

/// A saved screenshot: the PNG bytes (kept for the clipboard) and where
/// they went. Free with `deinit`.
pub const Saved = struct {
    png: []u8,
    width: u32,
    height: u32,
    file_buffer: [save_path.max_path_length]u8 = undefined,
    file_length: usize = 0,
    directory_buffer: [save_path.max_path_length]u8 = undefined,
    directory_length: usize = 0,

    /// The saved file's whole path.
    pub fn file(self: *const Saved) []const u8 {
        return self.file_buffer[0..self.file_length];
    }

    /// The folder the file is in.
    pub fn directory(self: *const Saved) []const u8 {
        return self.directory_buffer[0..self.directory_length];
    }

    /// The file's name without its folder.
    pub fn fileName(self: *const Saved) []const u8 {
        return std.fs.path.basename(self.file());
    }

    /// Frees the PNG bytes with the allocator that made them.
    pub fn deinit(self: *Saved, allocator: std.mem.Allocator) void {
        allocator.free(self.png);
        self.* = undefined;
    }
};

/// The index of the output to capture: the one called `wanted` when given
/// (null when none is), else the one called `focused`, else the first.
pub fn findOutput(connection: *const Connection, wanted: ?[]const u8, focused: ?[]const u8) ?usize {
    var names: [max_outputs][]const u8 = undefined;
    return pickOutput(outputNames(connection, &names), wanted, focused);
}

/// `findOutput` over a plain list of names, for tests.
pub fn pickOutput(names: []const []const u8, wanted: ?[]const u8, focused: ?[]const u8) ?usize {
    if (wanted) |name| return indexOfName(names, name);
    if (focused) |name| {
        if (indexOfName(names, name)) |index| return index;
    }
    return if (names.len == 0) null else 0;
}

fn indexOfName(names: []const []const u8, name: []const u8) ?usize {
    for (names, 0..) |candidate, index| {
        if (std.mem.eql(u8, candidate, name)) return index;
    }
    return null;
}

/// Captures the output at `index` and saves it at once, with no UI.
/// `home` expands a `~` in the folder. The caller owns the result.
pub fn saveOutputNow(
    io: std.Io,
    allocator: std.mem.Allocator,
    connection: *const Connection,
    index: usize,
    settings: *const schema.Screenshot,
    home: ?[]const u8,
) !Saved {
    var picture = try screen_capture.captureOutput(allocator, connection, index);
    defer picture.deinit(allocator);
    log.info("screenshot: captured 1 output(s)", .{});
    return savePicture(io, allocator, picture.pixels, picture.width, picture.height, settings, home);
}

/// Captures every output (up to `max_outputs`) into `pictures`, in output
/// order, and returns how many there are. On failure nothing is kept; on
/// success the caller frees each picture.
pub fn captureAll(allocator: std.mem.Allocator, connection: *const Connection, pictures: *[max_outputs]screen_capture.Picture) !usize {
    const count = @min(connection.outputCount(), max_outputs);
    if (count == 0) return error.NoOutputs;
    var captured: usize = 0;
    errdefer for (pictures[0..captured]) |*picture| picture.deinit(allocator);
    while (captured < count) : (captured += 1) {
        pictures[captured] = try screen_capture.captureOutput(allocator, connection, captured);
    }
    log.info("screenshot: captured {d} output(s)", .{count});
    return count;
}

/// Fills `names` with the outputs' names ("" when unknown) and returns them.
pub fn outputNames(connection: *const Connection, names: *[max_outputs][]const u8) []const []const u8 {
    const count = @min(connection.outputCount(), max_outputs);
    for (0..count) |index| names[index] = connection.outputName(index) orelse "";
    return names[0..count];
}

/// Encodes `pixels` (XRGB8888, `width` x `height`) and writes the PNG to
/// the path the settings name for this moment, making the folder when
/// missing. The caller owns the result.
pub fn savePicture(
    io: std.Io,
    allocator: std.mem.Allocator,
    pixels: []const u32,
    width: u32,
    height: u32,
    settings: *const schema.Screenshot,
    home: ?[]const u8,
) !Saved {
    var saved = Saved{ .png = try png_write.encodeXrgb(allocator, pixels, width, height), .width = width, .height = height };
    errdefer allocator.free(saved.png);
    const path = try save_path.resolve(
        &saved.directory_buffer,
        &saved.file_buffer,
        settings.directory.slice(),
        settings.filename.slice(),
        home,
        wallClockSeconds(),
    );
    saved.directory_length = path.directory.len;
    saved.file_length = path.file.len;
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, saved.directory());
    try cwd.writeFile(io, .{ .sub_path = saved.file(), .data = saved.png });
    log.info("screenshot: saved {s} ({d}x{d})", .{ saved.file(), width, height });
    return saved;
}

fn wallClockSeconds() i64 {
    var now: linux.timespec = undefined;
    // Cannot fail for the realtime clock with a valid pointer.
    _ = linux.clock_gettime(.REALTIME, &now);
    return now.sec;
}

test "a named output wins, else the focused one, else the first" {
    const names = [_][]const u8{ "DP-1", "HDMI-A-1" };
    try std.testing.expectEqual(@as(?usize, 1), pickOutput(&names, "HDMI-A-1", "DP-1"));
    try std.testing.expectEqual(@as(?usize, null), pickOutput(&names, "eDP-1", null));
    try std.testing.expectEqual(@as(?usize, 1), pickOutput(&names, null, "HDMI-A-1"));
    try std.testing.expectEqual(@as(?usize, 0), pickOutput(&names, null, "gone"));
    try std.testing.expectEqual(@as(?usize, null), pickOutput(&.{}, null, null));
}

test "a picture is saved as a PNG under a made folder" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var directory_buffer: [save_path.max_path_length]u8 = undefined;
    const home = try std.fmt.bufPrint(&directory_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var settings = schema.Screenshot{};
    settings.filename = try schema.Path.of("shot.png");

    const pixels = [_]u32{ 0xff0000, 0x00ff00 };
    var saved = try savePicture(std.testing.io, std.testing.allocator, &pixels, 2, 1, &settings, home);
    defer saved.deinit(std.testing.allocator);

    try std.testing.expectEqualStrings("shot.png", saved.fileName());
    try std.testing.expect(std.mem.endsWith(u8, saved.directory(), "/Pictures/Screenshots"));
    const written = try tmp.dir.readFileAlloc(std.testing.io, "Pictures/Screenshots/shot.png", std.testing.allocator, .unlimited);
    defer std.testing.allocator.free(written);
    try std.testing.expectEqualSlices(u8, saved.png, written);
}
