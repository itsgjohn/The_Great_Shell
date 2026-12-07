// SPDX-License-Identifier: GPL-3.0-or-later
//! Starts the app of a desktop entry: its `Exec` line split into arguments
//! (field codes dropped), put behind the configured terminal for
//! `Terminal=true` apps, then run detached from the shell in the home folder.

const std = @import("std");
const Entry = @import("desktop_entry.zig").Entry;
const exec_line = @import("exec_line.zig");
const spawner = @import("spawner.zig");

/// Runs `entry`'s program detached, with `home` as its folder when known.
/// `terminal` runs it when the entry asks for a terminal. `allocator` only
/// holds the arguments during the call.
pub fn launch(allocator: std.mem.Allocator, entry: Entry, terminal: []const u8, home: ?[]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arguments = try commandOf(arena.allocator(), entry, terminal);
    try spawner.spawnDetached(allocator, arguments, home);
}

/// The arguments that run `entry`, allocated with `allocator`.
pub fn commandOf(allocator: std.mem.Allocator, entry: Entry, terminal: []const u8) ![]const []const u8 {
    const arguments = try exec_line.split(allocator, entry.exec);
    if (!entry.terminal) return arguments;
    return exec_line.inTerminal(allocator, terminal, arguments);
}

const testing = std.testing;

test "a terminal app runs behind the terminal" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const entry = Entry{ .id = "top.desktop", .name = "Top", .exec = "htop %F", .terminal = true };
    const command = try commandOf(arena.allocator(), entry, "foot");
    try testing.expectEqual(@as(usize, 3), command.len);
    try testing.expectEqualStrings("foot", command[0]);
    try testing.expectEqualStrings("-e", command[1]);
    try testing.expectEqualStrings("htop", command[2]);
}

test "a plain app runs as its Exec line says" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const entry = Entry{ .id = "sh.desktop", .name = "Sh", .exec = "sh -c 'touch x'" };
    const command = try commandOf(arena.allocator(), entry, "foot");
    try testing.expectEqual(@as(usize, 3), command.len);
    try testing.expectEqualStrings("touch x", command[2]);
}

test "launching true works and leaves nothing behind" {
    const entry = Entry{ .id = "true.desktop", .name = "True", .exec = "true" };
    try launch(testing.allocator, entry, "foot", null);
}
