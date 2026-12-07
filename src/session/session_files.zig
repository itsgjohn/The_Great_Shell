// SPDX-License-Identifier: GPL-3.0-or-later
//! The session files the shell ships (Mango keybinds, an optional systemd user
//! unit and an optional runit service): their text, where they are installed,
//! and what installing one should do. Pure text work; `session_command.zig`
//! touches the disk.

const std = @import("std");

/// Which install option asks for a file.
pub const Group = enum {
    /// Always installed.
    mango,
    /// Only with `--systemd`.
    systemd,
    /// Only with `--runit`.
    runit,
};

/// The optional groups the user asked for.
pub const Selection = struct {
    systemd: bool = false,
    runit: bool = false,
};

/// One shipped session file.
pub const SessionFile = struct {
    group: Group,
    /// True for a script that must be runnable.
    executable: bool = false,
    /// Short name used in messages.
    name: []const u8,
    /// Where it goes, relative to `$XDG_CONFIG_HOME`.
    config_path: []const u8,
    text: []const u8,
};

/// Every file, in the order they are installed and printed.
pub const all = [_]SessionFile{
    .{ .group = .mango, .name = "Mango keybinds", .config_path = "mango/ryoku-shell.conf", .text = @embedFile("session_mango_conf") },
    .{ .group = .systemd, .name = "systemd user unit", .config_path = "systemd/user/ryoku-shell.service", .text = @embedFile("session_service") },
    .{ .group = .runit, .name = "runit service", .config_path = "ryoku/runit/ryoku-shell/run", .executable = true, .text = @embedFile("session_runit_run") },
};

/// True when `file` belongs to the keybinds or to a group the user asked for.
pub fn isSelected(file: SessionFile, selection: Selection) bool {
    return switch (file.group) {
        .mango => true,
        .systemd => selection.systemd,
        .runit => selection.runit,
    };
}

/// The line the user adds to their Mango config to load the keybinds.
pub const source_line = "source=~/.config/mango/ryoku-shell.conf";
/// The command the user runs to start the shell with the systemd session.
pub const enable_command = "systemctl --user enable ryoku-shell.service";
/// Note printed after installing the runit service. Links are the user's to
/// make, so none are created here.
pub const runit_note =
    "To let runit supervise the shell, link the folder into your user service\n" ++
    "directory (for example: ln -s ~/.config/ryoku/runit/ryoku-shell ~/service/)\n" ++
    "and delete the exec_once line from the Mango snippet. The runsvdir must\n" ++
    "see WAYLAND_DISPLAY and XDG_RUNTIME_DIR.\n";

/// What installing one file should do.
pub const Action = enum {
    /// The file is missing: write it.
    create,
    /// The file already holds our text: leave it.
    unchanged,
    /// The user changed the file and `force` was not given: leave it.
    refuse,
    /// The user changed the file and `force` was given: replace it.
    overwrite,
};

/// Decides what to do with `file` given what is on disk (`existing`, null when
/// the file is missing). Comparing with our own text is how a user edit is
/// noticed, so no extra bookkeeping file is needed.
pub fn decide(file: SessionFile, existing: ?[]const u8, force: bool) Action {
    const current = existing orelse return .create;
    if (std.mem.eql(u8, current, file.text)) return .unchanged;
    return if (force) .overwrite else .refuse;
}

/// Writes `$config_home/<file.config_path>` into `buffer`.
pub fn installPath(buffer: []u8, config_home: []const u8, file: SessionFile) error{NoSpaceLeft}![]const u8 {
    return std.fmt.bufPrint(buffer, "{s}/{s}", .{ config_home, file.config_path });
}

test "a missing file is created" {
    try std.testing.expectEqual(Action.create, decide(all[0], null, false));
}

test "our own text is left alone" {
    try std.testing.expectEqual(Action.unchanged, decide(all[0], all[0].text, false));
    try std.testing.expectEqual(Action.unchanged, decide(all[0], all[0].text, true));
}

test "a changed file is refused unless forced" {
    try std.testing.expectEqual(Action.refuse, decide(all[1], "edited", false));
    try std.testing.expectEqual(Action.overwrite, decide(all[1], "edited", true));
}

test "install paths sit under the config home" {
    var buffer: [128]u8 = undefined;
    try std.testing.expectEqualStrings(
        "/cfg/systemd/user/ryoku-shell.service",
        try installPath(&buffer, "/cfg", all[1]),
    );
}

test "the unit is bound to the graphical session" {
    try std.testing.expect(std.mem.indexOf(u8, all[1].text, "PartOf=graphical-session.target") != null);
    try std.testing.expect(std.mem.indexOf(u8, all[1].text, "WantedBy=graphical-session.target") != null);
    try std.testing.expect(std.mem.indexOf(u8, all[1].text, "ryoku-shell daemon") != null);
}

test "only the keybinds are selected by default" {
    try std.testing.expect(isSelected(all[0], .{}));
    try std.testing.expect(!isSelected(all[1], .{}));
    try std.testing.expect(!isSelected(all[2], .{}));
}

test "options select their own file" {
    try std.testing.expect(isSelected(all[1], .{ .systemd = true }));
    try std.testing.expect(!isSelected(all[2], .{ .systemd = true }));
    try std.testing.expect(isSelected(all[2], .{ .runit = true }));
}

test "the runit script is a POSIX shell script that runs the daemon" {
    try std.testing.expect(std.mem.startsWith(u8, all[2].text, "#!/bin/sh\n"));
    try std.testing.expect(all[2].executable);
    try std.testing.expect(std.mem.indexOf(u8, all[2].text, "daemon") != null);
}

test "the keybinds start the daemon by default" {
    try std.testing.expect(std.mem.indexOf(u8, all[0].text, "\nexec_once=ryoku-shell daemon\n") != null);
}
