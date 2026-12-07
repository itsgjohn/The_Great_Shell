// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the app launcher into the loop: it follows `[launcher]`, answers
//! the `launcher toggle|show|hide` commands, takes the keys the launcher's
//! keyboard delivers, and hands the bars what the panel shows. It needs no
//! poll slots: keys come over the Wayland connection, and the key repeat
//! timer belongs to the panel's keyboard (polled by the event loop).

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const overlay_shows = @import("../overlays/overlay_shows.zig");
const poll_slot = @import("poll_slot.zig");
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const launcher_module = @import("../launcher/launcher.zig");
const Launcher = launcher_module.Launcher;

/// Usage line for a `launcher` command without a known verb.
const usage_reply = "err usage: launcher toggle|show|hide\n";
const ok_reply = "ok\n";
const disabled_reply = "disabled\n";

/// The launcher as a loop source (see `sources.zig`).
pub const LauncherSource = struct {
    /// Keys and clicks arrive through the Wayland connection.
    pub const slot_count = 0;

    launcher: Launcher,

    /// A closed source; `sync` sets it up.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: launcher_module.Environment) LauncherSource {
        return .{ .launcher = Launcher.init(io, allocator, environment) };
    }

    /// Follows the `[launcher]` settings.
    pub fn sync(self: *LauncherSource, config: *const schema.Config) void {
        self.launcher.sync(config);
    }

    /// Hides the launcher and frees what it holds.
    pub fn close(self: *LauncherSource) void {
        self.launcher.close();
    }

    /// Nothing to poll.
    pub fn setPollFds(_: *LauncherSource, _: *[slot_count]posix.pollfd) i32 {
        return poll_slot.wait_forever;
    }

    /// Nothing to handle: keys and commands come in by other ways.
    pub fn process(_: *LauncherSource, _: *const [slot_count]posix.pollfd) bool {
        return false;
    }

    /// Hands the panel what the launcher shows (nothing while closed).
    pub fn show(self: *const LauncherSource, bars: *BarSet) void {
        overlay_shows.showLauncher(bars, self.launcher.view());
    }

    /// The compositor closed the launcher's surface: mark the launcher
    /// closed and hand the panel the empty view.
    pub fn surfaceGone(self: *LauncherSource, bars: *BarSet) void {
        self.launcher.surfaceGone();
        self.show(bars);
    }

    /// Runs `launcher <argument>` and returns the reply line.
    pub fn reply(self: *LauncherSource, argument: ?[]const u8) []const u8 {
        const word = argument orelse return usage_reply;
        const verb = std.meta.stringToEnum(launcher_module.Verb, word) orelse return usage_reply;
        return switch (self.launcher.command(verb)) {
            .done => ok_reply,
            .disabled => disabled_reply,
        };
    }

    /// Handles one keyboard event. True when the panel must be shown the
    /// launcher again.
    pub fn handleKey(self: *LauncherSource, event: KeyEvent) bool {
        const key = switch (event) {
            .key => |key| key,
            .enter, .leave => return false,
        };
        if (key.state == .released) return false;
        return self.launcher.handleKey(.{ .symbol = key.symbol, .text = key.text.slice(), .ctrl = key.modifiers.ctrl });
    }

    /// Handles what the pointer did on the launcher. True when the panel
    /// must be shown the launcher again.
    pub fn handlePointer(self: *LauncherSource, input: launcher_module.PointerInput) bool {
        return self.launcher.handlePointer(input);
    }
};

test "the commands answer with their state" {
    var source = LauncherSource.init(std.testing.io, std.testing.allocator, .{
        .apps = .{ .data_home = ".zig-cache/tmp/no-such-launcher-data", .data_dirs = ".zig-cache/tmp/no-such-launcher-data" },
    });
    defer source.close();
    try std.testing.expectEqualStrings(disabled_reply, source.reply("show"));
    try std.testing.expectEqualStrings(usage_reply, source.reply("bogus"));
    try std.testing.expectEqualStrings(usage_reply, source.reply(null));
    var config = schema.Config{};
    config.launcher.enabled = true;
    source.sync(&config);
    try std.testing.expectEqualStrings(ok_reply, source.reply("toggle"));
    try std.testing.expect(source.launcher.is_open);
    try std.testing.expectEqualStrings(ok_reply, source.reply("hide"));
    try std.testing.expect(!source.launcher.is_open);
}
