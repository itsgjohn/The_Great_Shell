// SPDX-License-Identifier: GPL-3.0-or-later
//! Reading the command line: which way `ryoku-shell` was asked to run, and the
//! line a client sends to the daemon.

const std = @import("std");
const protocol = @import("ipc/protocol.zig");

const daemon_argument = "daemon";
const preset_argument = "preset";
const install_session_argument = "install-session";
const commands_argument = "commands";

/// How the program was asked to run.
pub const Mode = union(enum) {
    /// No arguments: explain how to call the program.
    usage,
    /// Run the shell.
    daemon,
    /// Manage the shipped example configs; these are the words after `preset`.
    preset: []const []const u8,
    /// Write or print the Mango keybinds and optional service files; the words after `install-session`.
    install_session: []const []const u8,
    /// Print every word `ryoku-shell` accepts as its first argument.
    commands,
    /// Send these words to the running daemon.
    client: []const []const u8,
};

/// Chooses the mode from `args`, which must not include the program's name.
pub fn parseArgs(args: []const []const u8) Mode {
    if (args.len == 0) return .usage;
    if (args.len == 1 and std.mem.eql(u8, args[0], daemon_argument)) return .daemon;
    if (args.len == 1 and std.mem.eql(u8, args[0], commands_argument)) return .commands;
    // Presets are files, so they work without a running daemon.
    if (std.mem.eql(u8, args[0], preset_argument)) return .{ .preset = args[1..] };
    if (std.mem.eql(u8, args[0], install_session_argument)) return .{ .install_session = args[1..] };
    return .{ .client = args };
}

/// Writes every word accepted as the first argument, one per line: the words
/// the program handles itself, then every daemon command. The daemon commands
/// come from `protocol.Command`, so the list cannot drift from the code.
pub fn writeCommandList(writer: *std.Io.Writer) !void {
    const own_words = [_][]const u8{ daemon_argument, preset_argument, install_session_argument, commands_argument };
    for (own_words) |word| {
        try writer.writeAll(word);
        try writer.writeByte('\n');
    }
    for (std.enums.values(protocol.Command)) |command| {
        try writer.writeAll(@tagName(command));
        try writer.writeByte('\n');
    }
}

/// Joins `args` with single spaces into one line ending in a newline, stored in
/// `buffer`. Fails with `error.CommandTooLong` if the line exceeds the
/// protocol's limit or the buffer.
pub fn joinCommand(buffer: []u8, args: []const []const u8) ![]const u8 {
    const limit = @min(buffer.len, protocol.max_line_length);
    var line: std.Io.Writer = .fixed(buffer[0..limit]);
    writeLine(&line, args) catch |err| switch (err) {
        // A fixed writer fails only when it is full.
        error.WriteFailed => return error.CommandTooLong,
    };
    return line.buffered();
}

fn writeLine(line: *std.Io.Writer, args: []const []const u8) std.Io.Writer.Error!void {
    for (args, 0..) |arg, index| {
        if (index > 0) try line.writeByte(' ');
        try line.writeAll(arg);
    }
    try line.writeByte('\n');
}

test "no arguments ask for the usage text" {
    try std.testing.expectEqual(Mode.usage, parseArgs(&.{}));
}

test "daemon runs the shell" {
    try std.testing.expectEqual(Mode.daemon, parseArgs(&.{"daemon"}));
}

test "other arguments go to the daemon" {
    const mode = parseArgs(&.{ "bar", "top" });
    try std.testing.expectEqual(@as(usize, 2), mode.client.len);
    try std.testing.expectEqualStrings("bar", mode.client[0]);
}

test "preset words are kept apart from the daemon commands" {
    const mode = parseArgs(&.{ "preset", "apply", "ryoku" });
    try std.testing.expectEqual(@as(usize, 2), mode.preset.len);
    try std.testing.expectEqualStrings("apply", mode.preset[0]);
    try std.testing.expectEqual(@as(usize, 0), parseArgs(&.{"preset"}).preset.len);
}

test "install-session words are kept apart from the daemon commands" {
    const mode = parseArgs(&.{ "install-session", "--print" });
    try std.testing.expectEqualStrings("--print", mode.install_session[0]);
}

test "daemon with more words is not the daemon mode" {
    try std.testing.expectEqual(@as(usize, 2), parseArgs(&.{ "daemon", "now" }).client.len);
}

test "words are joined into one line" {
    var buffer: [protocol.max_line_length]u8 = undefined;
    const line = try joinCommand(&buffer, &.{ "bar", "top", "toggle" });
    try std.testing.expectEqualStrings("bar top toggle\n", line);
}

test "a line of exactly the longest length is accepted" {
    var buffer: [protocol.max_line_length + 1]u8 = undefined;
    const word: [protocol.max_line_length - 1]u8 = @splat('x');
    const line = try joinCommand(&buffer, &.{&word});
    try std.testing.expectEqual(@as(usize, protocol.max_line_length), line.len);
}

test "a line over the longest length is refused" {
    var buffer: [protocol.max_line_length + 1]u8 = undefined;
    const word: [protocol.max_line_length]u8 = @splat('x');
    try std.testing.expectError(error.CommandTooLong, joinCommand(&buffer, &.{&word}));
}

test "commands lists the accepted words" {
    try std.testing.expectEqual(Mode.commands, parseArgs(&.{"commands"}));
}

test "commands with more words is a daemon command" {
    try std.testing.expectEqual(@as(usize, 2), parseArgs(&.{ "commands", "extra" }).client.len);
}

test "the command list holds the own words and every daemon command" {
    var buffer: [1024]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try writeCommandList(&writer);
    const text = writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, text, "daemon\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "install-session\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "ping\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, text, "settings\n") != null);
    const own_word_count = 4;
    const expected = own_word_count + std.enums.values(protocol.Command).len;
    try std.testing.expectEqual(expected, std.mem.count(u8, text, "\n"));
}
