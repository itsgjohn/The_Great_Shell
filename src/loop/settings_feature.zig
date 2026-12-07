// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the settings window into the loop: it follows the loaded config
//! (`[settings] enabled` and the values the window shows), runs
//! `settings toggle|show|hide [section]`, takes the keys and clicks the
//! window's surface delivers, and writes what the window asks for into
//! `shell.conf`. The file watcher then reloads the shell, and the window
//! shows the reloaded values. It polls nothing.

const std = @import("std");
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const settings_window = @import("../settings/settings_window.zig");
const settings_requests = @import("../settings/settings_requests.zig");
const keys = @import("../settings/settings_keys.zig");

/// The settings window as a loop feature (see `sources.zig`).
pub const SettingsFeature = struct {
    io: std.Io,
    /// Holds the file text only while a write runs.
    allocator: std.mem.Allocator,
    window: settings_window.SettingsWindow = .{},
    /// The config file the window writes; null when there is none.
    file_path: ?[]const u8 = null,

    /// A closed source; `sync` sets it up.
    pub fn init(io: std.Io, allocator: std.mem.Allocator) SettingsFeature {
        return .{ .io = io, .allocator = allocator };
    }

    /// Tells the window which file to write; `path` must outlive the source.
    pub fn attachFile(self: *SettingsFeature, path: ?[]const u8) void {
        self.file_path = path;
    }

    /// Follows the loaded config; `config` must outlive the source.
    pub fn sync(self: *SettingsFeature, config: *const schema.Config) void {
        self.window.sync(config);
    }

    /// Hides the window.
    pub fn close(self: *SettingsFeature) void {
        self.window.hide();
    }

    /// Hands the panel what the window shows (nothing while closed).
    pub fn show(self: *const SettingsFeature, bars: *BarSet) void {
        bars.showOverlay(.settings, self.window.view());
    }

    /// The compositor closed the window's surface.
    pub fn surfaceGone(self: *SettingsFeature, bars: *BarSet) void {
        self.window.surfaceGone();
        self.show(bars);
    }

    /// Runs `verb` on the window (the `settings toggle|show|hide` command),
    /// opening it on `section` when one is named.
    pub fn command(self: *SettingsFeature, verb: settings_window.Verb, section: ?[]const u8) settings_window.CommandResult {
        return self.window.command(verb, section);
    }

    /// Opens the window on its current page (the control centre's button).
    pub fn open(self: *SettingsFeature) void {
        _ = self.window.command(.show, null);
    }

    /// Handles one pressed or repeated key; `heights` are the window's scrolled
    /// areas. True when the panel must be shown the window again.
    pub fn handleKey(self: *SettingsFeature, pressed: KeyEvent.Key, heights: settings_window.Heights) bool {
        const key = keys.Key{
            .symbol = pressed.symbol,
            .text = pressed.text.slice(),
            .shift = pressed.modifiers.shift,
            .ctrl = pressed.modifiers.ctrl,
        };
        if (pressed.state == .repeated and !keys.repeats(key)) return false;
        return self.finish(self.window.handleKey(key, heights));
    }

    /// Handles what the pointer did on the window. True when the panel must
    /// be shown the window again.
    pub fn handlePointer(self: *SettingsFeature, input: settings_window.PointerInput, heights: settings_window.Heights) bool {
        return self.finish(self.window.handlePointer(input, heights));
    }

    // Writes what the window asked for and shows a refusal in the window.
    fn finish(self: *SettingsFeature, outcome: settings_window.Outcome) bool {
        const write = outcome.write orelse return outcome.changed;
        const value: ?[]const u8 = if (write.value) |*text| text.slice() else null;
        const result = settings_requests.writeSetting(self.io, self.allocator, self.file_path, write.section, write.key, value);
        self.window.setWriteResult(switch (result) {
            .written => null,
            .failed => |reason| reason,
        });
        return true;
    }
};

test "the window opens only while the settings window is enabled" {
    var source = SettingsFeature.init(std.testing.io, std.testing.allocator);
    defer source.close();
    try std.testing.expectEqual(settings_window.CommandResult.disabled, source.command(.show, null));
}
