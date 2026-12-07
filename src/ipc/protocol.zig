// SPDX-License-Identifier: GPL-3.0-or-later
//! The words spoken over the daemon's socket: a client sends one command line,
//! the daemon answers with one reply line. Only text is handled here.

const std = @import("std");

/// Longest command line, including its newline.
pub const max_line_length = 4096;
/// Longest reply the daemon builds: the error text around a whole command line.
pub const max_reply_length = unknown_prefix.len + max_line_length + 1;

/// Longest message `errorReply` keeps; longer ones are cut.
pub const max_error_message_length = 512;

/// The reply line to a command that did what it was asked.
pub const ok_line = "ok\n";
/// The reply line to a command for a feature that is turned off.
pub const disabled_line = "disabled\n";

const ok_reply = "ok";
const error_prefix = "err ";
const unknown_prefix = error_prefix ++ "unknown command: ";
const empty_reply = error_prefix ++ "empty command";
const missing_reply_message = "no reply from the daemon";
/// Longest argument kept for a command; longer ones are cut, so they match
/// no known argument.
pub const max_argument_length = 32;

/// What separates the words of a line.
const word_separators = " \n";

/// The commands the daemon understands. Their names are what the user types.
pub const Command = enum { ping, quit, reload, notifications, dnd, volume, brightness, launcher, power, overview, lock, clipboard, controls, wallpaper, screenshot, settings };

/// What a reply means for the client.
pub const ClientResult = union(enum) {
    /// Success with nothing to print.
    ok,
    /// The command failed; the message goes to stderr.
    failure: []const u8,
    /// Success with text that goes to stdout.
    output: []const u8,
};

/// Returns the command named by the first word of `line`, or null if the line
/// is blank or the word names no command.
pub fn parseCommand(line: []const u8) ?Command {
    const name = firstWord(line) orelse return null;
    return std.meta.stringToEnum(Command, name);
}

/// Returns the reply line for the command line `line`, ending in a newline.
/// It is stored in `buffer`; `max_reply_length` bytes are always enough.
pub fn replyFor(buffer: []u8, line: []const u8) ![]const u8 {
    if (parseCommand(line) != null) return std.fmt.bufPrint(buffer, "{s}\n", .{ok_reply});

    const name = firstWord(line) orelse return std.fmt.bufPrint(buffer, "{s}\n", .{empty_reply});
    return std.fmt.bufPrint(buffer, "{s}{s}\n", .{ unknown_prefix, name });
}

/// Returns the reply line `err <message>`, for a command that failed after the
/// daemon acted on it. The message is cut at `max_error_message_length`.
pub fn errorReply(buffer: []u8, message: []const u8) ![]const u8 {
    const shown = message[0..@min(message.len, max_error_message_length)];
    return std.fmt.bufPrint(buffer, "{s}{s}\n", .{ error_prefix, shown });
}

/// Returns the reply line `ok`.
pub fn okReply(buffer: []u8) ![]const u8 {
    return std.fmt.bufPrint(buffer, "{s}\n", .{ok_reply});
}

/// Sorts the daemon's `reply` into success, failure or text to print. The
/// result points into `reply`.
pub fn classifyReply(reply: []const u8) ClientResult {
    const text = std.mem.trimEnd(u8, reply, "\n");
    // A daemon that closed without a word must not look like success.
    if (text.len == 0) return .{ .failure = missing_reply_message };
    if (std.mem.eql(u8, text, ok_reply)) return .ok;
    if (std.mem.startsWith(u8, text, error_prefix)) {
        return .{ .failure = text[error_prefix.len..] };
    }
    return .{ .output = text };
}

/// Returns the second word of `line`, the argument of commands like
/// `dnd toggle`, or null when there is none.
pub fn argumentOf(line: []const u8) ?[]const u8 {
    var words = std.mem.tokenizeAny(u8, line, word_separators);
    _ = words.next();
    return words.next();
}

/// Returns the third word of `line`, the number of `volume set 40`, or null
/// when there is none.
pub fn valueOf(line: []const u8) ?[]const u8 {
    var words = std.mem.tokenizeAny(u8, line, word_separators);
    _ = words.next();
    _ = words.next();
    return words.next();
}

/// Returns word number `index` of `line` (0 is the command), or null when
/// the line has fewer words. Unlike `argumentOf` it never cuts the word, so
/// it suits file paths.
pub fn wordAt(line: []const u8, index: usize) ?[]const u8 {
    var words = std.mem.tokenizeAny(u8, line, word_separators);
    var position: usize = 0;
    while (words.next()) |word| : (position += 1) {
        if (position == index) return word;
    }
    return null;
}

/// Returns the line from word number `index` to its end, trailing blanks and
/// newline cut, or null when the line has fewer words. Values that hold
/// spaces (`settings set bar.right clock, tray`) come through here.
pub fn restFrom(line: []const u8, index: usize) ?[]const u8 {
    const word = wordAt(line, index) orelse return null;
    const offset = @intFromPtr(word.ptr) - @intFromPtr(line.ptr);
    return std.mem.trimEnd(u8, line[offset..], word_separators);
}

fn firstWord(line: []const u8) ?[]const u8 {
    var words = std.mem.tokenizeAny(u8, line, word_separators);
    return words.next();
}

test "ping and quit are recognised" {
    try std.testing.expectEqual(Command.ping, parseCommand("ping\n").?);
    try std.testing.expectEqual(Command.quit, parseCommand("quit  \n").?);
}

test "only the first word names the command" {
    try std.testing.expectEqual(Command.ping, parseCommand("ping now\n").?);
}

test "unknown and blank lines name no command" {
    try std.testing.expectEqual(null, parseCommand("bogus\n"));
    try std.testing.expectEqual(null, parseCommand("  \n"));
    try std.testing.expectEqual(null, parseCommand(""));
}

test "the notification commands are recognised with their argument" {
    try std.testing.expectEqual(Command.notifications, parseCommand("notifications list\n").?);
    try std.testing.expectEqual(Command.dnd, parseCommand("dnd toggle\n").?);
    try std.testing.expectEqualStrings("toggle", argumentOf("dnd toggle\n").?);
    try std.testing.expectEqualStrings("list", argumentOf("notifications   list extra\n").?);
    try std.testing.expectEqual(null, argumentOf("dnd\n"));
}

test "the volume and brightness commands carry a word and a number" {
    try std.testing.expectEqual(Command.volume, parseCommand("volume set 40\n").?);
    try std.testing.expectEqual(Command.brightness, parseCommand("brightness up\n").?);
    try std.testing.expectEqualStrings("set", argumentOf("volume set 40\n").?);
    try std.testing.expectEqualStrings("40", valueOf("volume set 40\n").?);
    try std.testing.expectEqual(null, valueOf("volume up\n"));
}

test "the wallpaper command carries a verb, a path and an output" {
    try std.testing.expectEqual(Command.wallpaper, parseCommand("wallpaper set /a/b.png DP-1\n").?);
    try std.testing.expectEqualStrings("set", wordAt("wallpaper set /a/b.png DP-1\n", 1).?);
    try std.testing.expectEqualStrings("/a/b.png", wordAt("wallpaper set /a/b.png DP-1\n", 2).?);
    try std.testing.expectEqualStrings("DP-1", wordAt("wallpaper set /a/b.png DP-1\n", 3).?);
    try std.testing.expectEqual(null, wordAt("wallpaper set /a/b.png\n", 3));
}

test "the settings command keeps a value with spaces" {
    try std.testing.expectEqual(Command.settings, parseCommand("settings set bar.right clock, tray\n").?);
    try std.testing.expectEqualStrings("clock, tray", restFrom("settings set bar.right clock, tray \n", 3).?);
    try std.testing.expectEqualStrings("bar.right", restFrom("settings get bar.right\n", 2).?);
    try std.testing.expectEqual(null, restFrom("settings set bar.center\n", 3));
}

test "the launcher command carries its verb" {
    try std.testing.expectEqual(Command.launcher, parseCommand("launcher toggle\n").?);
    try std.testing.expectEqualStrings("toggle", argumentOf("launcher toggle\n").?);
}

test "the overview command carries its verb" {
    try std.testing.expectEqual(Command.overview, parseCommand("overview toggle\n").?);
    try std.testing.expectEqualStrings("toggle", argumentOf("overview toggle\n").?);
}

test "the power command carries its verb" {
    try std.testing.expectEqual(Command.power, parseCommand("power show\n").?);
    try std.testing.expectEqualStrings("show", argumentOf("power show\n").?);
}

test "the controls command carries its verb" {
    try std.testing.expectEqual(Command.controls, parseCommand("controls toggle\n").?);
    try std.testing.expectEqualStrings("toggle", argumentOf("controls toggle\n").?);
}

test "the clipboard command carries its verb and index" {
    try std.testing.expectEqual(Command.clipboard, parseCommand("clipboard copy 2\n").?);
    try std.testing.expectEqualStrings("copy", argumentOf("clipboard copy 2\n").?);
    try std.testing.expectEqualStrings("2", valueOf("clipboard copy 2\n").?);
}

test "lock is recognised" {
    try std.testing.expectEqual(Command.lock, parseCommand("lock\n").?);
}

test "reload is recognised" {
    try std.testing.expectEqual(Command.reload, parseCommand("reload\n").?);
}

test "an error reply carries its message" {
    var buffer: [max_reply_length]u8 = undefined;
    try std.testing.expectEqualStrings("err line 3: bad\n", try errorReply(&buffer, "line 3: bad"));
    try std.testing.expectEqualStrings("ok\n", try okReply(&buffer));
}

test "a long error message is cut to fit" {
    var buffer: [max_reply_length]u8 = undefined;
    const message: [max_line_length]u8 = @splat('y');
    const reply = try errorReply(&buffer, &message);
    try std.testing.expectEqual(error_prefix.len + max_error_message_length + 1, reply.len);
}

test "a known command is answered with ok" {
    var buffer: [max_reply_length]u8 = undefined;
    try std.testing.expectEqualStrings("ok\n", try replyFor(&buffer, "ping\n"));
    try std.testing.expectEqualStrings("ok\n", try replyFor(&buffer, "quit\n"));
}

test "an unknown command is answered with its name" {
    var buffer: [max_reply_length]u8 = undefined;
    const reply = try replyFor(&buffer, "bogus now\n");
    try std.testing.expectEqualStrings("err unknown command: bogus\n", reply);
}

test "a blank line is answered with an error" {
    var buffer: [max_reply_length]u8 = undefined;
    try std.testing.expectEqualStrings("err empty command\n", try replyFor(&buffer, "\n"));
}

test "the longest unknown command still fits in a reply" {
    var buffer: [max_reply_length]u8 = undefined;
    const line: [max_line_length]u8 = @splat('x');
    const reply = try replyFor(&buffer, &line);
    try std.testing.expect(std.mem.endsWith(u8, reply, "x\n"));
}

test "an ok reply is success" {
    try std.testing.expectEqual(ClientResult.ok, classifyReply("ok\n"));
}

test "an err reply is a failure with its message" {
    const result = classifyReply("err unknown command: bogus\n");
    try std.testing.expectEqualStrings("unknown command: bogus", result.failure);
}

test "any other reply is output" {
    try std.testing.expectEqualStrings("okay then", classifyReply("okay then\n").output);
}

test "an empty reply is a failure" {
    try std.testing.expectEqualStrings(missing_reply_message, classifyReply("").failure);
}
