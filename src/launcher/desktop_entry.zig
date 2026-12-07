// SPDX-License-Identifier: GPL-3.0-or-later
//! Reads one `.desktop` file into an `Entry` and decides whether the launcher
//! should list it. Only the `[Desktop Entry]` group and unlocalised keys are
//! read; `Name[de]` and friends are ignored for now.

const std = @import("std");

/// One launchable app. Every slice points into memory owned by the allocator
/// given to `parse` (the index uses an arena, so nothing is freed one by one).
pub const Entry = struct {
    /// The desktop-file id, such as `org.gnome.Calculator.desktop`.
    id: []const u8,
    name: []const u8,
    generic_name: []const u8 = "",
    comment: []const u8 = "",
    /// The `Keywords` list with its `;` separators turned into spaces.
    keywords: []const u8 = "",
    exec: []const u8,
    icon: []const u8 = "",
    /// The window class the app says its windows have; the dock matches
    /// windows to apps with it.
    startup_wm_class: []const u8 = "",
    terminal: bool = false,
    no_display: bool = false,
    hidden: bool = false,
    /// Raw `;`-separated desktop names, empty when the key is absent.
    only_show_in: []const u8 = "",
    not_show_in: []const u8 = "",
};

const group_header = "[Desktop Entry]";

/// Reads `text`. Returns null when the file is not a usable application: no
/// `[Desktop Entry]` group, a `Type` other than `Application`, or no `Name`
/// or `Exec`. Strings are copied with `allocator`; the caller frees them
/// (normally by dropping an arena).
pub fn parse(allocator: std.mem.Allocator, id: []const u8, text: []const u8) std.mem.Allocator.Error!?Entry {
    var entry = Entry{ .id = try allocator.dupe(u8, id), .name = "", .exec = "" };
    var is_application = false;
    var in_group = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            // A second group ends the part we care about.
            if (in_group) break;
            in_group = std.mem.eql(u8, line, group_header);
            continue;
        }
        if (!in_group) continue;
        const separator = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..separator], " \t");
        const value = std.mem.trim(u8, line[separator + 1 ..], " \t");
        if (std.mem.eql(u8, key, "Type")) is_application = std.mem.eql(u8, value, "Application");
        try applyKey(allocator, &entry, key, value);
    }
    if (!is_application or entry.name.len == 0 or entry.exec.len == 0) return null;
    return entry;
}

fn applyKey(allocator: std.mem.Allocator, entry: *Entry, key: []const u8, value: []const u8) std.mem.Allocator.Error!void {
    if (std.mem.eql(u8, key, "Name")) {
        entry.name = try unescape(allocator, value);
    } else if (std.mem.eql(u8, key, "GenericName")) {
        entry.generic_name = try unescape(allocator, value);
    } else if (std.mem.eql(u8, key, "Comment")) {
        entry.comment = try unescape(allocator, value);
    } else if (std.mem.eql(u8, key, "Keywords")) {
        entry.keywords = try spaceSeparated(allocator, value);
    } else if (std.mem.eql(u8, key, "Exec")) {
        // Exec has its own quoting rules, handled by `exec_line.zig`.
        entry.exec = try allocator.dupe(u8, value);
    } else if (std.mem.eql(u8, key, "Icon")) {
        entry.icon = try allocator.dupe(u8, value);
    } else if (std.mem.eql(u8, key, "StartupWMClass")) {
        entry.startup_wm_class = try allocator.dupe(u8, value);
    } else if (std.mem.eql(u8, key, "Terminal")) {
        entry.terminal = std.mem.eql(u8, value, "true");
    } else if (std.mem.eql(u8, key, "NoDisplay")) {
        entry.no_display = std.mem.eql(u8, value, "true");
    } else if (std.mem.eql(u8, key, "Hidden")) {
        entry.hidden = std.mem.eql(u8, value, "true");
    } else if (std.mem.eql(u8, key, "OnlyShowIn")) {
        entry.only_show_in = try allocator.dupe(u8, value);
    } else if (std.mem.eql(u8, key, "NotShowIn")) {
        entry.not_show_in = try allocator.dupe(u8, value);
    }
}

/// Turns the escapes `\s \n \t \r \\` of a desktop-file string into the
/// characters they stand for. An unknown escape keeps its backslash.
fn unescape(allocator: std.mem.Allocator, value: []const u8) std.mem.Allocator.Error![]const u8 {
    var out = try allocator.alloc(u8, value.len);
    var length: usize = 0;
    var index: usize = 0;
    while (index < value.len) : (index += 1) {
        const char = value[index];
        if (char == '\\' and index + 1 < value.len) {
            const replacement: ?u8 = switch (value[index + 1]) {
                's' => ' ',
                'n' => '\n',
                't' => '\t',
                'r' => '\r',
                '\\' => '\\',
                else => null,
            };
            if (replacement) |byte| {
                out[length] = byte;
                length += 1;
                index += 1;
                continue;
            }
        }
        out[length] = char;
        length += 1;
    }
    return out[0..length];
}

fn spaceSeparated(allocator: std.mem.Allocator, value: []const u8) std.mem.Allocator.Error![]const u8 {
    const out = try allocator.dupe(u8, value);
    std.mem.replaceScalar(u8, out, ';', ' ');
    return std.mem.trim(u8, out, " ");
}

/// True when the launcher should list `entry` on the desktops named in
/// `current_desktops` (the `XDG_CURRENT_DESKTOP` value, `:`-separated).
pub fn isListed(entry: Entry, current_desktops: []const u8) bool {
    if (entry.hidden or entry.no_display) return false;
    if (entry.only_show_in.len > 0 and !sharesDesktop(entry.only_show_in, current_desktops)) return false;
    if (entry.not_show_in.len > 0 and sharesDesktop(entry.not_show_in, current_desktops)) return false;
    return true;
}

/// True when the `;`-separated list `wanted` and the `:`-separated list
/// `current` have a desktop name in common.
fn sharesDesktop(wanted: []const u8, current: []const u8) bool {
    var wanted_names = std.mem.tokenizeScalar(u8, wanted, ';');
    while (wanted_names.next()) |wanted_name| {
        var current_names = std.mem.tokenizeScalar(u8, current, ':');
        while (current_names.next()) |current_name| {
            if (std.ascii.eqlIgnoreCase(wanted_name, current_name)) return true;
        }
    }
    return false;
}

test "a plain application is read with all its keys" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text =
        \\# comment
        \\[Desktop Entry]
        \\Type=Application
        \\Name=Text Editor
        \\Name[de]=Texteditor
        \\GenericName=Editor
        \\Comment=Edit\sfiles
        \\Keywords=notes;write;
        \\StartupWMClass=Editor-App
        \\Exec=editor %F
        \\Icon=editor
        \\Terminal=true
        \\
        \\[Desktop Action new]
        \\Name=New Window
        \\Exec=editor --new
    ;
    const entry = (try parse(arena.allocator(), "editor.desktop", text)).?;
    try std.testing.expectEqualStrings("editor.desktop", entry.id);
    try std.testing.expectEqualStrings("Text Editor", entry.name);
    try std.testing.expectEqualStrings("Editor", entry.generic_name);
    try std.testing.expectEqualStrings("Edit files", entry.comment);
    try std.testing.expectEqualStrings("notes write", entry.keywords);
    try std.testing.expectEqualStrings("editor %F", entry.exec);
    try std.testing.expectEqualStrings("editor", entry.icon);
    try std.testing.expectEqualStrings("Editor-App", entry.startup_wm_class);
    try std.testing.expect(entry.terminal);
}

test "files that are not applications are refused" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    try std.testing.expectEqual(@as(?Entry, null), try parse(allocator, "a.desktop", "[Desktop Entry]\nType=Link\nName=A\nExec=a\n"));
    try std.testing.expectEqual(@as(?Entry, null), try parse(allocator, "a.desktop", "[Desktop Entry]\nType=Application\nExec=a\n"));
    try std.testing.expectEqual(@as(?Entry, null), try parse(allocator, "a.desktop", "[Desktop Entry]\nType=Application\nName=A\n"));
    try std.testing.expectEqual(@as(?Entry, null), try parse(allocator, "a.desktop", "[Other]\nType=Application\nName=A\nExec=a\n"));
    try std.testing.expectEqual(@as(?Entry, null), try parse(allocator, "a.desktop", ""));
}

test "keys after the first group are not read as the entry" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text = "[Desktop Entry]\nType=Application\nName=A\nExec=a\n[Desktop Action x]\nName=B\nExec=b\n";
    const entry = (try parse(arena.allocator(), "a.desktop", text)).?;
    try std.testing.expectEqualStrings("A", entry.name);
    try std.testing.expectEqualStrings("a", entry.exec);
}

test "NoDisplay and Hidden entries are not listed" {
    const base = Entry{ .id = "a", .name = "A", .exec = "a" };
    try std.testing.expect(isListed(base, "Mango"));
    var hidden = base;
    hidden.hidden = true;
    try std.testing.expect(!isListed(hidden, "Mango"));
    var no_display = base;
    no_display.no_display = true;
    try std.testing.expect(!isListed(no_display, "Mango"));
}

test "OnlyShowIn and NotShowIn follow the current desktop" {
    var entry = Entry{ .id = "a", .name = "A", .exec = "a", .only_show_in = "GNOME;KDE;" };
    try std.testing.expect(!isListed(entry, "Mango"));
    try std.testing.expect(isListed(entry, "ubuntu:gnome"));
    entry.only_show_in = "";
    entry.not_show_in = "Mango;";
    try std.testing.expect(!isListed(entry, "mango"));
    try std.testing.expect(isListed(entry, "KDE"));
    try std.testing.expect(isListed(entry, ""));
}
