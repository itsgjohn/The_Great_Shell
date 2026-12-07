// SPDX-License-Identifier: GPL-3.0-or-later
//! `ryoku-shell preset list|show <name>|apply <name>`. A file operation: it
//! never talks to the daemon, which notices the new `shell.conf` through its
//! config watcher.

const std = @import("std");
const presets = @import("presets.zig");
const config_path = @import("../config/config_path.zig");

const failure_status = 1;
const usage_status = 2;
const error_prefix = "ryoku-shell: ";
const temporary_suffix = ".preset-tmp";
/// Room to gather a message before it is written out.
const output_buffer_size = 512;
const usage_text = "usage: ryoku-shell preset list|show <name>|apply <name>\n";

/// Where the config file is looked for: the two variables that decide it.
pub const Environment = struct {
    xdg_config_home: ?[]const u8,
    home: ?[]const u8,
};

/// Runs `preset` with the words after it (`args`) and returns the exit status.
pub fn run(io: std.Io, environment: Environment, args: []const []const u8) !u8 {
    var stdout_buffer: [output_buffer_size]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    var stderr_buffer: [output_buffer_size]u8 = undefined;
    var stderr = std.Io.File.stderr().writerStreaming(io, &stderr_buffer);

    const status = try dispatch(io, environment, args, &stdout.interface, &stderr.interface);
    try stdout.interface.flush();
    try stderr.interface.flush();
    return status;
}

fn dispatch(
    io: std.Io,
    environment: Environment,
    args: []const []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    if (args.len == 1 and std.mem.eql(u8, args[0], "list")) return list(stdout);
    if (args.len == 2 and std.mem.eql(u8, args[0], "show")) return show(args[1], stdout, stderr);
    if (args.len == 2 and std.mem.eql(u8, args[0], "apply")) return applyPreset(io, environment, args[1], stdout, stderr);
    try stderr.writeAll(usage_text);
    return usage_status;
}

fn list(stdout: *std.Io.Writer) !u8 {
    for (presets.all) |preset| try stdout.print("{s}\n", .{preset.name});
    return 0;
}

fn show(name: []const u8, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !u8 {
    const preset = presets.find(name) orelse return unknownPreset(name, stderr);
    try stdout.writeAll(preset.text);
    return 0;
}

fn unknownPreset(name: []const u8, stderr: *std.Io.Writer) !u8 {
    try stderr.print(error_prefix ++ "unknown preset '{s}' (try `ryoku-shell preset list`)\n", .{name});
    return failure_status;
}

fn applyPreset(
    io: std.Io,
    environment: Environment,
    name: []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    const preset = presets.find(name) orelse return unknownPreset(name, stderr);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try config_path.filePath(&path_buffer, environment.xdg_config_home, environment.home) orelse {
        try stderr.writeAll(error_prefix ++ "no config folder: set XDG_CONFIG_HOME or HOME\n");
        return failure_status;
    };
    install(io, path, preset.text, stdout) catch |err| {
        try stderr.print(error_prefix ++ "cannot write {s}: {s}\n", .{ path, @errorName(err) });
        return failure_status;
    };
    try stdout.print("applied preset {s} to {s}\n", .{ name, path });
    return 0;
}

// Keeps the old file as a backup, then puts the new text in place with a
// rename, so the watching daemon never reads half a file.
fn install(io: std.Io, path: []const u8, text: []const u8, stdout: *std.Io.Writer) !void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |directory| try cwd.createDirPath(io, directory);
    try backUp(io, path, stdout);

    var temporary_buffer: [std.Io.Dir.max_path_bytes + temporary_suffix.len]u8 = undefined;
    const temporary_path = try std.fmt.bufPrint(&temporary_buffer, "{s}{s}", .{ path, temporary_suffix });
    try cwd.writeFile(io, .{ .sub_path = temporary_path, .data = text });
    try std.Io.Dir.rename(cwd, temporary_path, cwd, path, io);
}

// Moves an existing config aside. Two applies in the same second would name
// the same backup and lose the first, so that case is refused.
fn backUp(io: std.Io, path: []const u8, stdout: *std.Io.Writer) !void {
    const cwd = std.Io.Dir.cwd();
    cwd.access(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    var backup_buffer: [std.Io.Dir.max_path_bytes + presets.backup_suffix_capacity]u8 = undefined;
    const backup = try presets.backupPathNow(&backup_buffer, path);
    if (cwd.access(io, backup, .{})) |_| return error.BackupAlreadyExists else |_| {}
    try std.Io.Dir.rename(cwd, path, cwd, backup, io);
    try stdout.print("backed up the old config to {s}\n", .{backup});
}

test "list prints every preset name" {
    var buffer: [output_buffer_size]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try std.testing.expectEqual(@as(u8, 0), try list(&out));
    try std.testing.expectEqualStrings("minimal\nryoku\n", out.buffered());
}

test "show prints the preset and refuses an unknown name" {
    var out_buffer: [output_buffer_size * 100]u8 = undefined;
    var out: std.Io.Writer = .fixed(&out_buffer);
    var err_buffer: [output_buffer_size]u8 = undefined;
    var err: std.Io.Writer = .fixed(&err_buffer);
    try std.testing.expectEqual(@as(u8, 0), try show("minimal", &out, &err));
    try std.testing.expectEqualStrings(presets.find("minimal").?.text, out.buffered());
    try std.testing.expectEqual(@as(u8, failure_status), try show("nope", &out, &err));
    try std.testing.expect(std.mem.indexOf(u8, err.buffered(), "unknown preset 'nope'") != null);
}

test "wrong words print the usage" {
    var out_buffer: [output_buffer_size]u8 = undefined;
    var out: std.Io.Writer = .fixed(&out_buffer);
    var err_buffer: [output_buffer_size]u8 = undefined;
    var err: std.Io.Writer = .fixed(&err_buffer);
    const environment = Environment{ .xdg_config_home = null, .home = null };
    try std.testing.expectEqual(@as(u8, usage_status), try dispatch(std.testing.io, environment, &.{}, &out, &err));
    try std.testing.expectEqual(@as(u8, usage_status), try dispatch(std.testing.io, environment, &.{ "apply", "a", "b" }, &out, &err));
    try std.testing.expectEqualStrings(usage_text ++ usage_text, err.buffered());
}

test "apply writes the file and keeps the old one" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var root_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root_length = try tmp.dir.realPathFile(std.testing.io, ".", &root_buffer);
    const environment = Environment{ .xdg_config_home = root_buffer[0..root_length], .home = null };
    var out_buffer: [output_buffer_size]u8 = undefined;
    var out: std.Io.Writer = .fixed(&out_buffer);
    var err_buffer: [output_buffer_size]u8 = undefined;
    var err: std.Io.Writer = .fixed(&err_buffer);

    try std.testing.expectEqual(@as(u8, 0), try applyPreset(std.testing.io, environment, "minimal", &out, &err));
    const first = try tmp.dir.readFileAlloc(std.testing.io, "ryoku/shell.conf", std.testing.allocator, .unlimited);
    defer std.testing.allocator.free(first);
    try std.testing.expectEqualStrings(presets.find("minimal").?.text, first);

    out.end = 0;
    try std.testing.expectEqual(@as(u8, 0), try applyPreset(std.testing.io, environment, "ryoku", &out, &err));
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "backed up the old config to") != null);
    const second = try tmp.dir.readFileAlloc(std.testing.io, "ryoku/shell.conf", std.testing.allocator, .unlimited);
    defer std.testing.allocator.free(second);
    try std.testing.expectEqualStrings(presets.find("ryoku").?.text, second);
}
