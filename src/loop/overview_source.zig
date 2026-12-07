// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the overview into the loop: it follows `[overview]`, answers the
//! `overview toggle|show|hide` commands, fetches Mango's monitors and
//! windows when it opens (and again on Mango changes while open, see
//! `refresh`), takes the keys and clicks the overview's surface delivers,
//! and sends the tag switch or window focus they lead to. Nothing is
//! fetched or kept while it is closed. It needs no poll slots.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const OnMonitor = @import("../overview/overview_panel.zig").OnMonitor;
const poll_slot = @import("poll_slot.zig");
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const mango_socket = @import("../mango/mango_socket.zig");
const MangoState = @import("../mango/mango_state.zig").MangoState;
const app_index = @import("../launcher/app_index.zig");
const overview_model = @import("../overview/overview_model.zig");
const overview_contents = @import("../overview/overview_contents.zig");
const OverviewIcons = @import("../overview/overview_icons.zig").OverviewIcons;

const usage_reply = "err usage: overview toggle|show|hide\n";
const ok_reply = "ok\n";
const disabled_reply = "disabled\n";
/// The one-shot requests used when the bars do not watch Mango.
const monitors_request = "get all-monitors";
const tags_request = "get all-tags";

/// The overview as a loop source (see `sources.zig`). Large: it holds
/// Mango's client list.
pub const OverviewSource = struct {
    /// Keys and clicks arrive through the Wayland connection.
    pub const slot_count = 0;

    io: std.Io,
    /// Scratch for Mango's replies; also frees the app index and icons.
    allocator: std.mem.Allocator,
    /// Mango's socket, null when Mango did not say.
    mango_path: ?[]const u8,
    model: overview_model.OverviewModel = .{},
    icons: OverviewIcons,
    /// The icon theme app pictures are looked up in (`[tray] icon_theme`).
    icon_theme: schema.Name = .{},

    /// A closed source; `sync` sets it up.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, mango_path: ?[]const u8, apps: app_index.Locations) OverviewSource {
        return .{ .io = io, .allocator = allocator, .mango_path = mango_path, .icons = OverviewIcons.init(allocator, io, apps) };
    }

    /// Follows the `[overview]` settings.
    pub fn sync(self: *OverviewSource, config: *const schema.Config) void {
        self.model.sync(config);
        self.icon_theme = config.tray.icon_theme;
        self.releaseWhenClosed();
    }

    /// Hides the overview and frees what it holds.
    pub fn close(self: *OverviewSource) void {
        self.model.sync(&schema.Config{});
        self.icons.deinit();
    }

    /// Nothing to poll.
    pub fn setPollFds(_: *OverviewSource, _: *[slot_count]posix.pollfd) i32 {
        return poll_slot.wait_forever;
    }

    /// Nothing to handle: keys, commands and Mango changes come in by other ways.
    pub fn process(_: *OverviewSource, _: *const [slot_count]posix.pollfd) bool {
        return false;
    }

    /// Hands the panel what the overview shows (nothing while closed).
    pub fn show(self: *const OverviewSource, bars: *BarSet) void {
        const view = self.model.view(&self.icons.pixels) orelse return bars.showOverlay(.overview, @as(?OnMonitor, null));
        const monitor = self.model.contents.monitor.name.slice();
        bars.showOverlay(.overview, @as(?OnMonitor, .{ .view = view, .monitor = monitor }));
    }

    /// The compositor closed the overview's surface: mark it closed and
    /// hand the panel the empty view.
    pub fn surfaceGone(self: *OverviewSource, bars: *BarSet) void {
        self.model.surfaceGone();
        self.releaseWhenClosed();
        self.show(bars);
    }

    /// Runs `overview <argument>` and returns the reply line.
    pub fn reply(self: *OverviewSource, argument: ?[]const u8, watched: ?*const MangoState) []const u8 {
        const word = argument orelse return usage_reply;
        const verb = std.meta.stringToEnum(overview_model.Verb, word) orelse return usage_reply;
        return switch (self.command(verb, watched)) {
            .done => ok_reply,
            .disabled => disabled_reply,
        };
    }

    /// Runs `verb` on the overview (the `overview` command). Mango is asked
    /// only when the verb opens the overview; `watched` is the bars' Mango
    /// state, if they follow Mango.
    pub fn command(self: *OverviewSource, verb: overview_model.Verb, watched: ?*const MangoState) overview_model.CommandResult {
        if (self.model.wouldOpen(verb)) self.fetch(watched);
        const result = self.model.command(verb);
        self.releaseWhenClosed();
        return result;
    }

    /// Fetches the windows again after Mango reported a change. True when
    /// the overview is open, so the panel must be shown it again.
    pub fn refresh(self: *OverviewSource, watched: ?*const MangoState) bool {
        if (!self.model.is_open) return false;
        self.fetch(watched);
        self.model.contentsChanged();
        return true;
    }

    /// Handles one pressed or repeated key. True when the panel must be shown the
    /// overview again.
    pub fn handleKey(self: *OverviewSource, key: KeyEvent.Key) bool {
        if (key.state == .repeated and !overview_model.isMovementKey(key.symbol)) return false;
        return self.finish(self.model.handleKey(key.symbol));
    }

    /// Handles what the pointer did on the overview. True when the panel
    /// must be shown the overview again.
    pub fn handlePointer(self: *OverviewSource, input: overview_model.PointerInput) bool {
        return self.finish(self.model.handlePointer(input));
    }

    // Sends the switch the overview closed for, if any. The tag goes first,
    // as focusing a window by id may not change the tag by itself.
    fn finish(self: *OverviewSource, outcome: overview_model.Outcome) bool {
        self.releaseWhenClosed();
        const tag_number = outcome.view_tag orelse return outcome.changed;
        const path = self.mango_path orelse return outcome.changed;
        mango_socket.viewTag(self.io, self.allocator, path, tag_number) catch |err| {
            std.log.warn("overview: cannot show tag {d}: {s}", .{ tag_number, @errorName(err) });
        };
        const id = outcome.focus orelse return outcome.changed;
        mango_socket.focusClient(self.io, self.allocator, path, id) catch |err| {
            std.log.warn("overview: cannot focus window {d}: {s}", .{ id, @errorName(err) });
        };
        return outcome.changed;
    }

    // Fills the contents from Mango: the monitors from `watched` (else a
    // one-shot request), the windows from `get all-clients`. Without Mango
    // the cells stay empty.
    fn fetch(self: *OverviewSource, watched: ?*const MangoState) void {
        const contents = &self.model.contents;
        contents.clients = .{};
        var asked: MangoState = .{};
        const path = self.mango_path orelse {
            std.log.warn("overview: MANGO_INSTANCE_SIGNATURE not set, no windows to show", .{});
            contents.build(.{});
            return;
        };
        const state = watched orelse self.askState(path, &asked);
        mango_socket.getClients(self.io, self.allocator, path, &contents.clients) catch |err| {
            std.log.warn("overview: cannot list the windows: {s}", .{@errorName(err)});
        };
        contents.build(overview_contents.MonitorInfo.fromState(state));
        self.icons.fill(&contents.clients, self.icon_theme.slice());
    }

    fn askState(self: *OverviewSource, path: []const u8, state: *MangoState) *const MangoState {
        for ([_][]const u8{ monitors_request, tags_request }) |request| {
            self.applyRequest(path, state, request) catch |err| {
                std.log.warn("overview: cannot ask Mango \"{s}\": {s}", .{ request, @errorName(err) });
            };
        }
        return state;
    }

    fn applyRequest(self: *OverviewSource, path: []const u8, state: *MangoState, request: []const u8) !void {
        const line = try mango_socket.request(self.io, self.allocator, path, request);
        defer self.allocator.free(line);
        _ = try state.applyLine(self.allocator, line);
    }

    // A closed overview keeps no app index or pictures.
    fn releaseWhenClosed(self: *OverviewSource) void {
        if (!self.model.is_open) self.icons.deinit();
    }
};

test "the commands answer with their state" {
    var source = OverviewSource.init(std.testing.io, std.testing.allocator, null, .{});
    defer source.close();
    source.sync(&schema.Config{});
    try std.testing.expectEqualStrings(disabled_reply, source.reply("show", null));
    try std.testing.expectEqualStrings(usage_reply, source.reply("bogus", null));
    try std.testing.expectEqualStrings(usage_reply, source.reply(null, null));
    try std.testing.expect(!source.refresh(null));
}
