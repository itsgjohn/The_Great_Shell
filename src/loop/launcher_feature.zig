// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the app launcher into the loop: it follows `[launcher]`, runs
//! the `launcher toggle|show|hide` commands, takes the keys the launcher's
//! keyboard delivers, and hands the bars what the panel shows. It polls no
//! file descriptors: keys come over the Wayland connection, and the key repeat
//! timer belongs to the panel's keyboard (polled by the event loop).

const std = @import("std");
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const launcher_module = @import("../launcher/launcher.zig");
const Launcher = launcher_module.Launcher;
const RequestRouter = @import("request_router.zig").RequestRouter;

/// The launcher as a loop feature (see `sources.zig`).
pub const LauncherFeature = struct {
    launcher: Launcher,

    /// A closed source; `sync` sets it up.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: launcher_module.Environment) LauncherFeature {
        return .{ .launcher = Launcher.init(io, allocator, environment) };
    }

    /// Follows the `[launcher]` settings.
    pub fn sync(self: *LauncherFeature, config: *const schema.Config) void {
        self.launcher.sync(config);
    }

    /// Hides the launcher and frees what it holds.
    pub fn close(self: *LauncherFeature) void {
        self.launcher.close();
    }

    /// Hands the panel what the launcher shows (nothing while closed).
    pub fn show(self: *const LauncherFeature, bars: *BarSet) void {
        bars.showOverlay(.launcher, self.launcher.view());
    }

    /// The compositor closed the launcher's surface: mark the launcher
    /// closed and hand the panel the empty view.
    pub fn surfaceGone(self: *LauncherFeature, bars: *BarSet) void {
        self.launcher.surfaceGone();
        self.show(bars);
    }

    /// Asks the clipboard to copy the calculator answer chosen since the
    /// last call, if any. The text stays in the launcher until the next key.
    pub fn leaveRequests(self: *LauncherFeature, router: *RequestRouter) void {
        const text = self.launcher.takeCopyRequest() orelse return;
        _ = router.push(.{ .copy_text = text });
    }

    /// Runs `verb` on the launcher (the `launcher` command).
    pub fn command(self: *LauncherFeature, verb: launcher_module.Verb) launcher_module.CommandResult {
        return self.launcher.command(verb);
    }

    /// Handles one pressed or repeated key. True when the panel must be shown the
    /// launcher again.
    pub fn handleKey(self: *LauncherFeature, key: KeyEvent.Key) bool {
        return self.launcher.handleKey(.{ .symbol = key.symbol, .text = key.text.slice(), .ctrl = key.modifiers.ctrl });
    }

    /// Handles what the pointer did on the launcher. True when the panel
    /// must be shown the launcher again.
    pub fn handlePointer(self: *LauncherFeature, input: launcher_module.PointerInput) bool {
        return self.launcher.handlePointer(input);
    }
};

test "the commands answer with their state" {
    var source = LauncherFeature.init(std.testing.io, std.testing.allocator, .{
        .apps = .{ .data_home = ".zig-cache/tmp/no-such-launcher-data", .data_dirs = ".zig-cache/tmp/no-such-launcher-data" },
    });
    defer source.close();
    try std.testing.expectEqual(launcher_module.CommandResult.disabled, source.command(.show));
    var config = schema.Config{};
    config.launcher.enabled = true;
    source.sync(&config);
    try std.testing.expectEqual(launcher_module.CommandResult.done, source.command(.toggle));
    try std.testing.expect(source.launcher.is_open);
    try std.testing.expectEqual(launcher_module.CommandResult.done, source.command(.hide));
    try std.testing.expect(!source.launcher.is_open);
}
