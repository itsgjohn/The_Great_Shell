// SPDX-License-Identifier: GPL-3.0-or-later
//! A tiny reader for Mango's `bind[flags]=MODIFIERS,KEY,COMMAND,PARAMETERS`
//! lines (syntax from Mango's wiki, "bindings-keys"), used to test that every
//! key in `session/mango-ryoku-shell.conf` runs a real `ryoku-shell` command.

const std = @import("std");
const cli = @import("../cli.zig");
const protocol = @import("../ipc/protocol.zig");
const osd_commands = @import("../osd/osd_commands.zig");
const launcher = @import("../launcher/launcher.zig");
const overview_model = @import("../overview/overview_model.zig");
const power_menu = @import("../power/power_menu.zig");
const control_centre = @import("../controls/control_centre.zig");
const settings_types = @import("../settings/settings_types.zig");
const clipboard_source = @import("../loop/clipboard_source.zig");
const screenshot_selection = @import("../screenshot/selection.zig");
const session_files = @import("session_files.zig");

const bind_prefix = "bind";
const program_name = "ryoku-shell";
const known_modifiers = [_][]const u8{ "SUPER", "CTRL", "ALT", "SHIFT", "NONE" };
const known_flags = "lsrpcn";
const spawn_command = "spawn";

/// One parsed `bind` line.
pub const Bind = struct {
    flags: []const u8,
    modifiers: []const u8,
    key: []const u8,
    command: []const u8,
    /// Everything after the command, commas included.
    parameters: []const u8,
};

/// Parses one config line. Returns null for blank lines, comments and lines
/// that are not binds; fails with `error.BadBind` for a malformed bind.
pub fn parseLine(line: []const u8) error{BadBind}!?Bind {
    const text = std.mem.trim(u8, line, " \t\r");
    if (!std.mem.startsWith(u8, text, bind_prefix)) return null;
    const equals = std.mem.indexOfScalar(u8, text, '=') orelse return error.BadBind;
    const flags = text[bind_prefix.len..equals];
    for (flags) |flag| {
        if (std.mem.indexOfScalar(u8, known_flags, flag) == null) return error.BadBind;
    }
    var fields = std.mem.splitScalar(u8, text[equals + 1 ..], ',');
    const modifiers = fields.next() orelse return error.BadBind;
    const key = fields.next() orelse return error.BadBind;
    const command = fields.next() orelse return error.BadBind;
    if (key.len == 0 or command.len == 0 or !validModifiers(modifiers)) return error.BadBind;
    return .{ .flags = flags, .modifiers = modifiers, .key = key, .command = command, .parameters = fields.rest() };
}

fn validModifiers(text: []const u8) bool {
    var names = std.mem.splitScalar(u8, text, '+');
    while (names.next()) |name| {
        if (!isKnownModifier(name)) return false;
    }
    return true;
}

fn isKnownModifier(name: []const u8) bool {
    for (known_modifiers) |known| {
        if (std.mem.eql(u8, name, known)) return true;
    }
    return false;
}

// True when the words after `ryoku-shell` are a command the daemon accepts,
// with a valid verb. The command word comes from the real CLI parser.
fn isValidShellCommand(words: []const []const u8) bool {
    const mode = cli.parseArgs(words);
    if (mode != .client) return false;
    const line = mode.client;
    const command = std.meta.stringToEnum(protocol.Command, line[0]) orelse return false;
    const verb: ?[]const u8 = if (line.len > 1) line[1] else null;
    const value: ?[]const u8 = if (line.len > 2) line[2] else null;
    return switch (command) {
        .launcher => isVerbOf(launcher.Verb, verb),
        .overview => isVerbOf(overview_model.Verb, verb),
        .power => isVerbOf(power_menu.Verb, verb),
        .controls => isVerbOf(control_centre.Verb, verb),
        .settings => isVerbOf(settings_types.Verb, verb),
        .clipboard => isVerbOf(clipboard_source.Verb, verb),
        .screenshot => isVerbOf(screenshot_selection.Mode, verb),
        .volume => isOsdChange(.volume, verb, value),
        .brightness => isOsdChange(.brightness, verb, value),
        .dnd => isOneOf(verb, &.{ "on", "off", "toggle" }),
        .lock, .ping, .quit, .reload => line.len == 1,
        .notifications, .wallpaper => false,
    };
}

fn isVerbOf(comptime Verb: type, word: ?[]const u8) bool {
    return std.meta.stringToEnum(Verb, word orelse return false) != null;
}

fn isOneOf(word: ?[]const u8, choices: []const []const u8) bool {
    const text = word orelse return false;
    for (choices) |choice| {
        if (std.mem.eql(u8, text, choice)) return true;
    }
    return false;
}

fn isOsdChange(subject: osd_commands.Subject, verb: ?[]const u8, value: ?[]const u8) bool {
    _ = osd_commands.parse(subject, verb, value) catch return false;
    return true;
}

// Splits "ryoku-shell a b" into words after the program name; null when the
// command does not start with the program name.
fn shellWords(parameters: []const u8, storage: [][]const u8) ?[]const []const u8 {
    var words = std.mem.tokenizeScalar(u8, parameters, ' ');
    if (!std.mem.eql(u8, words.next() orelse return null, program_name)) return null;
    var count: usize = 0;
    while (words.next()) |word| : (count += 1) {
        if (count == storage.len) return null;
        storage[count] = word;
    }
    return storage[0..count];
}

test "a bind line is split into its fields" {
    const bind = (try parseLine("bindl=NONE,XF86AudioMute,spawn,ryoku-shell volume mute")).?;
    try std.testing.expectEqualStrings("l", bind.flags);
    try std.testing.expectEqualStrings("NONE", bind.modifiers);
    try std.testing.expectEqualStrings("XF86AudioMute", bind.key);
    try std.testing.expectEqualStrings("spawn", bind.command);
    try std.testing.expectEqualStrings("ryoku-shell volume mute", bind.parameters);
}

test "comments and other settings are not binds" {
    try std.testing.expect(try parseLine("# bind=SUPER,q,killclient") == null);
    try std.testing.expect(try parseLine("exec_once=waybar") == null);
    try std.testing.expect(try parseLine("") == null);
}

test "malformed binds are refused" {
    try std.testing.expectError(error.BadBind, parseLine("bind=SUPER,q"));
    try std.testing.expectError(error.BadBind, parseLine("bind=HYPER,q,killclient"));
    try std.testing.expectError(error.BadBind, parseLine("bindx=SUPER,q,killclient"));
    try std.testing.expectError(error.BadBind, parseLine("bind SUPER,q,killclient"));
}

test "the shell validator knows verbs and refuses nonsense" {
    try std.testing.expect(isValidShellCommand(&.{ "launcher", "toggle" }));
    try std.testing.expect(isValidShellCommand(&.{ "volume", "set", "40" }));
    try std.testing.expect(isValidShellCommand(&.{"lock"}));
    try std.testing.expect(!isValidShellCommand(&.{ "launcher", "flip" }));
    try std.testing.expect(!isValidShellCommand(&.{ "volume", "set", "400" }));
    try std.testing.expect(!isValidShellCommand(&.{"bogus"}));
    try std.testing.expect(!isValidShellCommand(&.{}));
}

test "every bind in the shipped snippet runs a real ryoku-shell command" {
    var lines = std.mem.splitScalar(u8, session_files.all[0].text, '\n');
    var bind_count: usize = 0;
    while (lines.next()) |line| {
        const bind = (try parseLine(line)) orelse continue;
        bind_count += 1;
        try std.testing.expectEqualStrings(spawn_command, bind.command);
        var storage: [4][]const u8 = undefined;
        const words = shellWords(bind.parameters, &storage) orelse {
            std.debug.print("not a ryoku-shell command: {s}\n", .{line});
            return error.TestUnexpectedResult;
        };
        if (!isValidShellCommand(words)) {
            std.debug.print("bad ryoku-shell command: {s}\n", .{line});
            return error.TestUnexpectedResult;
        }
    }
    try std.testing.expect(bind_count >= 14);
}
