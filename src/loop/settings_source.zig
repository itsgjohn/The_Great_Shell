// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the settings window into the loop: it follows the loaded config
//! (`[settings] enabled` and the values the window shows), answers
//! `settings toggle|show|hide [section]`, takes the keys and clicks the
//! window's surface delivers, and writes what the window asks for into
//! `shell.conf`. The file watcher then reloads the shell, and the window
//! shows the reloaded values. It needs no poll slots.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const poll_slot = @import("poll_slot.zig");
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const settings_window = @import("../settings/settings_window.zig");
const settings_requests = @import("../settings/settings_requests.zig");
const keys = @import("../settings/settings_keys.zig");

const usage_reply = "err usage: settings toggle|show|hide [section]\n";
const ok_reply = "ok\n";
const disabled_reply = "disabled\n";
const unknown_section_reply = "err unknown section\n";

/// The settings window as a loop source (see `sources.zig`).
pub const SettingsSource = struct {
    /// Keys and clicks arrive through the Wayland connection.
    pub const slot_count = 0;

    io: std.Io,
    /// Holds the file text only while a write runs.
    allocator: std.mem.Allocator,
    window: settings_window.SettingsWindow = .{},
    /// The config file the window writes; null when there is none.
    file_path: ?[]const u8 = null,

    /// A closed source; `sync` sets it up.
    pub fn init(io: std.Io, allocator: std.mem.Allocator) SettingsSource {
        return .{ .io = io, .allocator = allocator };
    }

    /// Tells the window which file to write; `path` must outlive the source.
    pub fn attachFile(self: *SettingsSource, path: ?[]const u8) void {
        self.file_path = path;
    }

    /// Follows the loaded config; `config` must outlive the source.
    pub fn sync(self: *SettingsSource, config: *const schema.Config) void {
        self.window.sync(config);
    }

    /// Hides the window.
    pub fn close(self: *SettingsSource) void {
        self.window.hide();
    }

    /// Nothing to poll.
    pub fn setPollFds(_: *SettingsSource, _: *[slot_count]posix.pollfd) i32 {
        return poll_slot.wait_forever;
    }

    /// Nothing to handle: keys and commands come in by other ways.
    pub fn process(_: *SettingsSource, _: *const [slot_count]posix.pollfd) bool {
        return false;
    }

    /// Hands the panel what the window shows (nothing while closed).
    pub fn show(self: *const SettingsSource, bars: *BarSet) void {
        bars.showOverlay(.settings, self.window.view());
    }

    /// The compositor closed the window's surface.
    pub fn surfaceGone(self: *SettingsSource, bars: *BarSet) void {
        self.window.surfaceGone();
        self.show(bars);
    }

    /// True for the verbs this source answers; the others are
    /// `settings_requests.zig`'s.
    pub fn isWindowVerb(word: ?[]const u8) bool {
        const verb = word orelse return false;
        return std.meta.stringToEnum(settings_window.Verb, verb) != null;
    }

    /// Runs `settings <verb> [section]` and returns the reply line.
    pub fn reply(self: *SettingsSource, verb_word: ?[]const u8, section: ?[]const u8) []const u8 {
        const verb = std.meta.stringToEnum(settings_window.Verb, verb_word orelse return usage_reply) orelse return usage_reply;
        return switch (self.command(verb, section)) {
            .done => ok_reply,
            .disabled => disabled_reply,
            .unknown_section => unknown_section_reply,
        };
    }

    /// Runs `verb` on the window (the `settings toggle|show|hide` command),
    /// opening it on `section` when one is named.
    pub fn command(self: *SettingsSource, verb: settings_window.Verb, section: ?[]const u8) settings_window.CommandResult {
        return self.window.command(verb, section);
    }

    /// Opens the window on its current page (the control centre's button).
    pub fn open(self: *SettingsSource) void {
        _ = self.window.command(.show, null);
    }

    /// Handles one pressed or repeated key; `heights` are the window's scrolled
    /// areas. True when the panel must be shown the window again.
    pub fn handleKey(self: *SettingsSource, pressed: KeyEvent.Key, heights: settings_window.Heights) bool {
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
    pub fn handlePointer(self: *SettingsSource, input: settings_window.PointerInput, heights: settings_window.Heights) bool {
        return self.finish(self.window.handlePointer(input, heights));
    }

    // Writes what the window asked for and shows a refusal in the window.
    fn finish(self: *SettingsSource, outcome: settings_window.Outcome) bool {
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

test "the window verbs answer with their state" {
    var source = SettingsSource.init(std.testing.io, std.testing.allocator);
    defer source.close();
    try std.testing.expectEqualStrings(disabled_reply, source.reply("show", null));
    try std.testing.expectEqualStrings(usage_reply, source.reply("bogus", null));
    try std.testing.expectEqualStrings(usage_reply, source.reply(null, null));
    try std.testing.expect(SettingsSource.isWindowVerb("toggle"));
    try std.testing.expect(!SettingsSource.isWindowVerb("get"));
    try std.testing.expect(!SettingsSource.isWindowVerb(null));
}
