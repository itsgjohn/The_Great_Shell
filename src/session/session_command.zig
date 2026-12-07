// SPDX-License-Identifier: GPL-3.0-or-later
//! `ryoku-shell install-session [--print] [--force] [--systemd] [--runit]`:
//! writes the Mango keybind snippet (and, when asked, the systemd user unit or
//! the runit service) under `$XDG_CONFIG_HOME`, or prints them.
//! It never talks to the daemon and never starts or enables anything itself.

const std = @import("std");
const session_files = @import("session_files.zig");

const failure_status = 1;
const usage_status = 2;
const error_prefix = "ryoku-shell: ";
const usage_text = "usage: ryoku-shell install-session [--print] [--force] [--systemd] [--runit]\n";
const output_buffer_size = 512;
const home_config_dir = "/.config";
/// Largest session file we compare against; ours are far smaller.
const max_file_bytes = 64 * 1024;

/// Where the config folder is looked for: the two variables that decide it.
pub const Environment = struct {
    xdg_config_home: ?[]const u8,
    home: ?[]const u8,
};

const Options = struct {
    print_only: bool = false,
    force: bool = false,
    selection: session_files.Selection = .{},
};

/// Runs `install-session` with the words after it (`args`) and returns the
/// exit status.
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

fn parseOptions(args: []const []const u8) ?Options {
    var options: Options = .{};
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "--print")) {
            options.print_only = true;
        } else if (std.mem.eql(u8, arg, "--force")) {
            options.force = true;
        } else if (std.mem.eql(u8, arg, "--systemd")) {
            options.selection.systemd = true;
        } else if (std.mem.eql(u8, arg, "--runit")) {
            options.selection.runit = true;
        } else return null;
    }
    return options;
}

fn dispatch(
    io: std.Io,
    environment: Environment,
    args: []const []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    const options = parseOptions(args) orelse {
        try stderr.writeAll(usage_text);
        return usage_status;
    };
    if (options.print_only) return printFiles(stdout, options.selection);

    var home_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const config_home = configHome(&home_buffer, environment) orelse {
        try stderr.writeAll(error_prefix ++ "no config folder: set XDG_CONFIG_HOME or HOME\n");
        return failure_status;
    };
    return installFiles(io, config_home, options, stdout, stderr);
}

// A shipped file is printed under a comment-free header line so the output can
// be split by eye; the files themselves are printed unchanged.
fn printFiles(stdout: *std.Io.Writer, selection: session_files.Selection) !u8 {
    for (session_files.all) |file| {
        if (!session_files.isSelected(file, selection)) continue;
        try stdout.print("==> {s} ({s})\n{s}\n", .{ file.name, file.config_path, file.text });
    }
    return 0;
}

fn configHome(buffer: []u8, environment: Environment) ?[]const u8 {
    if (environment.xdg_config_home) |base| {
        if (base.len > 0) return base;
    }
    const home = environment.home orelse return null;
    if (home.len == 0) return null;
    return std.fmt.bufPrint(buffer, "{s}" ++ home_config_dir, .{home}) catch null;
}

fn installFiles(
    io: std.Io,
    config_home: []const u8,
    options: Options,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    var refused = false;
    for (session_files.all) |file| {
        if (!session_files.isSelected(file, options.selection)) continue;
        const outcome = installOne(io, config_home, file, options.force, stdout) catch |err| {
            try stderr.print(error_prefix ++ "cannot install {s}: {s}\n", .{ file.name, @errorName(err) });
            return failure_status;
        };
        if (outcome == .refuse) {
            refused = true;
            try stderr.print(error_prefix ++ "{s} was changed by you; not overwritten (use --force)\n", .{file.name});
        }
    }
    if (refused) return failure_status;
    try stdout.print("Add this line to your Mango config:\n  {s}\n", .{session_files.source_line});
    try stdout.writeAll("The shell then starts with Mango (the exec_once line in the snippet).\n");
    if (options.selection.systemd) {
        try stdout.print("To start it from systemd instead, run:\n  {s}\n", .{session_files.enable_command});
    }
    if (options.selection.runit) try stdout.writeAll(session_files.runit_note);
    return 0;
}

// Installs one file and reports what was done.
fn installOne(
    io: std.Io,
    config_home: []const u8,
    file: session_files.SessionFile,
    force: bool,
    stdout: *std.Io.Writer,
) !session_files.Action {
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try session_files.installPath(&path_buffer, config_home, file);
    const cwd = std.Io.Dir.cwd();

    var content_buffer: [max_file_bytes]u8 = undefined;
    const existing = readExisting(io, cwd, path, &content_buffer);
    const action = session_files.decide(file, existing, force);
    switch (action) {
        .create, .overwrite => {
            if (std.fs.path.dirname(path)) |directory| try cwd.createDirPath(io, directory);
            try cwd.writeFile(io, .{ .sub_path = path, .data = file.text });
            if (file.executable) {
                try cwd.setFilePermissions(io, path, .executable_file, .{});
            }
            try stdout.print("wrote {s}\n", .{path});
        },
        .unchanged => try stdout.print("unchanged {s}\n", .{path}),
        .refuse => {},
    }
    return action;
}

// Returns the file's content, or null when it does not exist. An unreadable or
// oversized file counts as "changed" (an empty marker that never matches).
fn readExisting(io: std.Io, cwd: std.Io.Dir, path: []const u8, buffer: []u8) ?[]const u8 {
    cwd.access(io, path, .{}) catch return null;
    return cwd.readFile(io, path, buffer) catch "";
}

test "options are read and unknown words are refused" {
    try std.testing.expect(parseOptions(&.{}).?.print_only == false);
    try std.testing.expect(parseOptions(&.{ "--print", "--force" }).?.force);
    try std.testing.expect(parseOptions(&.{"--now"}) == null);
    const both = parseOptions(&.{ "--systemd", "--runit" }).?;
    try std.testing.expect(both.selection.systemd and both.selection.runit);
    try std.testing.expect(!parseOptions(&.{}).?.selection.systemd);
}

test "print shows only the keybinds by default" {
    var buffer: [16 * 1024]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    try std.testing.expectEqual(@as(u8, 0), try printFiles(&out, .{}));
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "bind=SUPER,space") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "[Service]") == null);
}

test "print adds the unit and the runit script when asked" {
    var buffer: [16 * 1024]u8 = undefined;
    var out: std.Io.Writer = .fixed(&buffer);
    _ = try printFiles(&out, .{ .systemd = true, .runit = true });
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "[Service]") != null);
    try std.testing.expect(std.mem.indexOf(u8, out.buffered(), "#!/bin/sh") != null);
}

test "the config folder falls back to home" {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("/x", configHome(&buffer, .{ .xdg_config_home = "/x", .home = "/h" }).?);
    try std.testing.expectEqualStrings("/h/.config", configHome(&buffer, .{ .xdg_config_home = "", .home = "/h" }).?);
    try std.testing.expect(configHome(&buffer, .{ .xdg_config_home = null, .home = null }) == null);
}
