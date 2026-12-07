// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns the `Exec=` value of a desktop file into an argument list: splits it
//! by shell-like quoting rules and removes the field codes (`%f`, `%U`, ...)
//! that stand for files or URLs the launcher never passes.

const std = @import("std");

/// Why an `Exec` line cannot be turned into a command.
pub const ExecError = error{
    UnterminatedQuote,
    /// Nothing is left after removing field codes.
    EmptyCommand,
} || std.mem.Allocator.Error;

/// Splits `exec` into arguments. The result and its strings are allocated
/// with `allocator`; pass an arena and drop it after launching.
///
/// Rules: spaces separate arguments; single quotes keep everything literally;
/// double quotes keep everything except that a backslash escapes `"`, `\`,
/// `$` and a backtick; outside quotes a backslash escapes the next character.
/// Single quotes are not in the desktop-entry spec, but GLib accepts them and
/// real files use them (`sh -c 'cmd'`). `%%` becomes `%`; every other `%x` is
/// removed, and an argument that was only a field code is dropped.
pub fn split(allocator: std.mem.Allocator, exec: []const u8) ExecError![]const []const u8 {
    var arguments: std.ArrayList([]const u8) = .empty;
    var current: std.ArrayList(u8) = .empty;
    var has_content = false;
    var index: usize = 0;
    while (index < exec.len) : (index += 1) {
        const char = exec[index];
        switch (char) {
            ' ', '\t' => {
                if (has_content) try arguments.append(allocator, try current.toOwnedSlice(allocator));
                has_content = false;
            },
            '\'' => {
                index = try appendSingleQuoted(allocator, &current, exec, index);
                has_content = true;
            },
            '"' => {
                index = try appendDoubleQuoted(allocator, &current, exec, index);
                has_content = true;
            },
            '\\' => {
                if (index + 1 < exec.len) index += 1;
                try current.append(allocator, exec[index]);
                has_content = true;
            },
            '%' => {
                if (index + 1 >= exec.len) continue;
                index += 1;
                if (exec[index] == '%') {
                    try current.append(allocator, '%');
                    has_content = true;
                }
            },
            else => {
                try current.append(allocator, char);
                has_content = true;
            },
        }
    }
    if (has_content) try arguments.append(allocator, try current.toOwnedSlice(allocator));
    if (arguments.items.len == 0) return error.EmptyCommand;
    return arguments.toOwnedSlice(allocator);
}

/// Copies a `'...'` section starting at `start` (the opening quote); returns
/// the index of the closing quote.
fn appendSingleQuoted(allocator: std.mem.Allocator, out: *std.ArrayList(u8), exec: []const u8, start: usize) ExecError!usize {
    const end = std.mem.indexOfScalarPos(u8, exec, start + 1, '\'') orelse return error.UnterminatedQuote;
    try out.appendSlice(allocator, exec[start + 1 .. end]);
    return end;
}

/// Copies a `"..."` section starting at `start`, handling backslash escapes
/// and `%%`; returns the index of the closing quote.
fn appendDoubleQuoted(allocator: std.mem.Allocator, out: *std.ArrayList(u8), exec: []const u8, start: usize) ExecError!usize {
    var index = start + 1;
    while (index < exec.len) : (index += 1) {
        const char = exec[index];
        if (char == '"') return index;
        if (char == '\\' and index + 1 < exec.len and std.mem.indexOfScalar(u8, "\"\\$`", exec[index + 1]) != null) {
            index += 1;
            try out.append(allocator, exec[index]);
        } else if (char == '%' and index + 1 < exec.len) {
            index += 1;
            if (exec[index] == '%') try out.append(allocator, '%');
        } else {
            try out.append(allocator, char);
        }
    }
    return error.UnterminatedQuote;
}

/// Puts `terminal -e` in front of `arguments`, for apps with `Terminal=true`.
/// The result is allocated with `allocator`; the strings are shared.
pub fn inTerminal(allocator: std.mem.Allocator, terminal: []const u8, arguments: []const []const u8) std.mem.Allocator.Error![]const []const u8 {
    const wrapped = try allocator.alloc([]const u8, arguments.len + 2);
    wrapped[0] = terminal;
    wrapped[1] = "-e";
    @memcpy(wrapped[2..], arguments);
    return wrapped;
}

fn expectSplit(exec: []const u8, expected: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const arguments = try split(arena.allocator(), exec);
    try std.testing.expectEqual(expected.len, arguments.len);
    for (expected, arguments) |want, got| try std.testing.expectEqualStrings(want, got);
}

test "plain arguments are split on spaces and tabs" {
    try expectSplit("firefox", &.{"firefox"});
    try expectSplit("  env  A=1\tfirefox  ", &.{ "env", "A=1", "firefox" });
}

test "field codes are removed and a lone one drops its argument" {
    try expectSplit("editor %F", &.{"editor"});
    try expectSplit("editor --open=%u %U %i %c %k", &.{ "editor", "--open=" });
    try expectSplit("viewer %f file", &.{ "viewer", "file" });
}

test "a doubled percent sign becomes one percent sign" {
    try expectSplit("printf 100%%", &.{ "printf", "100%" });
    try expectSplit("printf \"50%%\"", &.{ "printf", "50%" });
}

test "single and double quotes group words" {
    try expectSplit("sh -c 'touch /tmp/a b'", &.{ "sh", "-c", "touch /tmp/a b" });
    try expectSplit("app \"two words\" x", &.{ "app", "two words", "x" });
    try expectSplit("app \"a \\\"q\\\" \\$HOME\"", &.{ "app", "a \"q\" $HOME" });
    try expectSplit("app \"back\\slash\"", &.{ "app", "back\\slash" });
}

test "an empty quoted argument is kept" {
    try expectSplit("app '' x", &.{ "app", "", "x" });
}

test "a backslash outside quotes escapes the next character" {
    try expectSplit("app two\\ words", &.{ "app", "two words" });
}

test "quotes can be joined to other text" {
    try expectSplit("app --name='A B'", &.{ "app", "--name=A B" });
}

test "a bad line is an error" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectError(error.UnterminatedQuote, split(arena.allocator(), "app 'oops"));
    try std.testing.expectError(error.UnterminatedQuote, split(arena.allocator(), "app \"oops"));
    try std.testing.expectError(error.EmptyCommand, split(arena.allocator(), ""));
    try std.testing.expectError(error.EmptyCommand, split(arena.allocator(), "  %F "));
}

test "terminal apps get the terminal in front" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const wrapped = try inTerminal(arena.allocator(), "foot", &.{ "htop", "-d", "5" });
    try std.testing.expectEqual(@as(usize, 5), wrapped.len);
    try std.testing.expectEqualStrings("foot", wrapped[0]);
    try std.testing.expectEqualStrings("-e", wrapped[1]);
    try std.testing.expectEqualStrings("htop", wrapped[2]);
}
