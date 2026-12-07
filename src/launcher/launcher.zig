// SPDX-License-Identifier: GPL-3.0-or-later
//! The launcher's behaviour: opening (building or refreshing the app list
//! and reading the use counts), turning keys and clicks into a new search,
//! a new selection, a launch or a close, and saying what the panel shows.
//! While `[launcher] enabled` is false it holds nothing and opens never.

const std = @import("std");
const schema = @import("../config/schema.zig");
const app_index = @import("app_index.zig");
const AppIndex = app_index.AppIndex;
const usage_counts = @import("usage.zig");
const Entry = @import("desktop_entry.zig").Entry;
const IconCache = @import("app_icons.zig").IconCache;
const app_launch = @import("app_launch.zig");
const launcher_state = @import("launcher_state.zig");
const launcher_results = @import("launcher_results.zig");
const launcher_layout = @import("launcher_layout.zig");
const launcher_painter = @import("launcher_painter.zig");
const calculator = @import("calculator.zig");

const RowView = launcher_painter.RowView;
pub const View = launcher_painter.View;
pub const KeyInput = launcher_state.KeyInput;

/// Where the launcher finds apps, icons and its use counts.
pub const Environment = struct {
    apps: app_index.Locations = .{},
    /// `$XDG_STATE_HOME`, for the use counts.
    state_home: ?[]const u8 = null,
};

/// What the pointer did on the launcher's surface.
pub const PointerInput = union(enum) {
    hover: launcher_layout.Hit,
    press: launcher_layout.Hit,
};

/// What a `launcher` command did.
pub const CommandResult = enum { done, disabled };

/// The three `launcher` commands.
pub const Verb = enum { toggle, show, hide };

/// "= " before the calculator answer.
const calc_prefix = "= ";

/// The launcher. Stays at one address once used: the view it hands out
/// points into it.
pub const Launcher = struct {
    io: std.Io,
    /// Holds the app list, the use counts and the icons.
    allocator: std.mem.Allocator,
    environment: Environment,
    settings: schema.Launcher = .{},
    icon_theme: schema.Name = .{},
    /// Built on the first open; kept while enabled.
    index: ?AppIndex = null,
    usage: usage_counts.Usage = .{},
    icons: ?IconCache = null,
    state: launcher_state.State = .{},
    results: launcher_results.Results = .{},
    rows: [launcher_results.max_rows]RowView = undefined,
    calc_title: [calc_prefix.len + calculator.max_result_bytes]u8 = undefined,
    is_open: bool = false,
    /// The calculator answer to copy, set by Enter on that row and taken by
    /// the clipboard (see `takeCopyRequest`).
    copy_bytes: [calculator.max_result_bytes]u8 = undefined,
    copy_len: ?usize = null,

    /// A closed launcher; `sync` sets it up from the config.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: Environment) Launcher {
        return .{ .io = io, .allocator = allocator, .environment = environment };
    }

    /// Takes the `[launcher]` settings; turning it off closes it and frees
    /// everything it held.
    pub fn sync(self: *Launcher, config: *const schema.Config) void {
        self.settings = config.launcher;
        self.icon_theme = config.tray.icon_theme;
        if (!config.launcher.enabled) return self.close();
        if (self.is_open) self.refresh();
    }

    /// Hides the launcher and frees the app list, use counts and icons.
    pub fn close(self: *Launcher) void {
        self.hide();
        if (self.index) |*index| index.deinit();
        self.index = null;
        self.usage.deinit(self.allocator);
        self.usage = .{};
        if (self.icons) |*icons| icons.deinit();
        self.icons = null;
    }

    /// Runs one `launcher` command. Nothing happens while disabled.
    pub fn command(self: *Launcher, verb: Verb) CommandResult {
        if (!self.settings.enabled) return .disabled;
        switch (verb) {
            .show => self.open(),
            .hide => self.hide(),
            .toggle => if (self.is_open) self.hide() else self.open(),
        }
        return .done;
    }

    /// What the panel shows, or null while closed.
    pub fn view(self: *const Launcher) ?View {
        if (!self.is_open) return null;
        return .{
            .query = self.state.query(),
            .rows = self.rows[0..self.results.rowCount()],
            .selected = self.state.selected,
            .panel_width = self.settings.width,
        };
    }

    /// Handles one key press or repeat. True when the panel must be shown
    /// the launcher again.
    pub fn handleKey(self: *Launcher, key: KeyInput) bool {
        if (!self.is_open) return false;
        switch (self.state.handleKey(key)) {
            .none => return false,
            .selection_moved => {},
            .query_changed => self.refresh(),
            .activate => self.activate(),
            .close => self.hide(),
        }
        return true;
    }

    /// Hovering a row selects it; clicking a row runs it; clicking the
    /// backdrop closes. True when the panel must be shown the launcher again.
    pub fn handlePointer(self: *Launcher, input: PointerInput) bool {
        if (!self.is_open) return false;
        switch (input) {
            .hover => |hit| switch (hit) {
                .row => |index| return self.state.select(index),
                .outside, .panel => return false,
            },
            .press => |hit| switch (hit) {
                .row => |index| {
                    _ = self.state.select(index);
                    self.activate();
                },
                .outside => self.hide(),
                .panel => return false,
            },
        }
        return true;
    }

    fn open(self: *Launcher) void {
        if (self.is_open) return;
        self.loadApps();
        self.loadUsage();
        if (self.icons == null) self.openIcons();
        self.state.reset();
        self.is_open = true;
        self.refresh();
        std.log.info("launcher: open ({d} apps)", .{self.entries().len});
    }

    /// The compositor closed the surface, so the launcher is closed as well.
    pub fn surfaceGone(self: *Launcher) void {
        self.hide();
    }

    fn hide(self: *Launcher) void {
        if (!self.is_open) return;
        self.is_open = false;
        self.state.reset();
        // A closed launcher keeps no pictures.
        if (self.icons) |*icons| icons.clear();
        std.log.info("launcher: closed", .{});
    }

    fn entries(self: *const Launcher) []const Entry {
        const index = self.index orelse return &.{};
        return index.entries;
    }

    // Builds the list on the first open, and again when an applications
    // folder changed since.
    fn loadApps(self: *Launcher) void {
        if (self.index) |*index| {
            if (!index.isStale(self.io)) return;
        } else {
            self.index = AppIndex.init(self.allocator);
        }
        self.index.?.load(self.io, self.environment.apps) catch |err| {
            std.log.warn("launcher: cannot read the apps: {s}", .{@errorName(err)});
        };
    }

    // Read on every open, so counts written by another shell are seen.
    fn loadUsage(self: *Launcher) void {
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = self.usagePath(&buffer) orelse return;
        const fresh = usage_counts.load(self.allocator, self.io, path) catch |err| {
            std.log.warn("launcher: cannot read the use counts: {s}", .{@errorName(err)});
            return;
        };
        self.usage.deinit(self.allocator);
        self.usage = fresh;
    }

    fn usagePath(self: *const Launcher, buffer: []u8) ?[]const u8 {
        return usage_counts.filePath(buffer, self.environment.state_home, self.environment.apps.home);
    }

    fn openIcons(self: *Launcher) void {
        const apps = self.environment.apps;
        self.icons = IconCache.init(self.allocator, self.io, self.icon_theme.slice(), apps.data_dirs, apps.home) catch |err| {
            std.log.warn("launcher: no icon lookup: {s}", .{@errorName(err)});
            return;
        };
    }

    // Ranks the apps for the search text and rebuilds the rows.
    fn refresh(self: *Launcher) void {
        const all = self.entries();
        self.results.compute(all, &self.usage, self.state.query(), self.settings.max_results);
        self.state.setRowCount(self.results.rowCount());
        for (0..self.results.rowCount()) |index| {
            self.rows[index] = switch (self.results.row(index)) {
                .calc => self.calcRow(),
                .app => |entry_index| self.appRow(all[entry_index]),
            };
        }
    }

    fn calcRow(self: *Launcher) RowView {
        const answer = self.results.calcText() orelse "";
        const title = std.fmt.bufPrint(&self.calc_title, "{s}{s}", .{ calc_prefix, answer }) catch calc_prefix;
        return .{ .kind = .calc, .title = title, .detail = self.state.query() };
    }

    fn appRow(self: *Launcher, entry: Entry) RowView {
        const pixels = if (self.icons) |*icons| icons.get(entry.icon) else null;
        return .{ .kind = .app, .title = entry.name, .detail = entry.generic_name, .icon_pixels = pixels };
    }

    /// The calculator answer the last Enter or click asked to copy, once.
    /// The owner passes it to the clipboard, which ignores it while off.
    pub fn takeCopyRequest(self: *Launcher) ?[]const u8 {
        const length = self.copy_len orelse return null;
        self.copy_len = null;
        return self.copy_bytes[0..length];
    }

    // Runs the selected row and closes. The calculator answer is logged and
    // left for the clipboard to copy.
    fn activate(self: *Launcher) void {
        if (self.state.row_count == 0) return;
        switch (self.results.row(self.state.selected)) {
            .calc => self.requestCalcCopy(),
            .app => |entry_index| self.launch(self.entries()[entry_index]),
        }
        self.hide();
    }

    fn requestCalcCopy(self: *Launcher) void {
        const answer = self.results.calcText() orelse return;
        std.log.info("launcher: calc {s} = {s}", .{ self.state.query(), answer });
        @memcpy(self.copy_bytes[0..answer.len], answer);
        self.copy_len = answer.len;
    }

    fn launch(self: *Launcher, entry: Entry) void {
        app_launch.launch(self.allocator, entry, self.settings.terminal.slice(), self.environment.apps.home) catch |err| {
            std.log.warn("launcher: cannot launch {s}: {s}", .{ entry.id, @errorName(err) });
            return;
        };
        std.log.info("launcher: launch {s}", .{entry.id});
        self.recordUse(entry.id);
    }

    // A count that cannot be saved only costs the ranking, so it is logged
    // and the launch stands.
    fn recordUse(self: *Launcher, id: []const u8) void {
        self.usage.increment(self.allocator, id) catch |err| {
            std.log.warn("launcher: cannot count the launch: {s}", .{@errorName(err)});
            return;
        };
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = self.usagePath(&buffer) orelse return;
        usage_counts.save(&self.usage, self.allocator, self.io, path) catch |err| {
            std.log.warn("launcher: cannot save the use counts: {s}", .{@errorName(err)});
        };
    }
};

const testing = std.testing;

/// A launcher over an empty folder, so no real apps are read.
fn emptyLauncher() Launcher {
    const environment = Environment{ .apps = .{ .data_home = ".zig-cache/tmp/no-such-launcher-data", .data_dirs = ".zig-cache/tmp/no-such-launcher-data" } };
    return Launcher.init(testing.io, testing.allocator, environment);
}

test "a disabled launcher refuses every command and shows nothing" {
    var launcher = emptyLauncher();
    defer launcher.close();
    launcher.sync(&schema.Config{});
    try testing.expectEqual(CommandResult.disabled, launcher.command(.show));
    try testing.expect(launcher.view() == null);
    try testing.expect(launcher.index == null);
}

test "toggle opens and closes, and keys only matter while open" {
    var launcher = emptyLauncher();
    defer launcher.close();
    var config = schema.Config{};
    config.launcher.enabled = true;
    launcher.sync(&config);
    try testing.expect(!launcher.handleKey(.{ .symbol = 'a', .text = "a" }));
    try testing.expectEqual(CommandResult.done, launcher.command(.toggle));
    try testing.expect(launcher.view() != null);
    try testing.expect(launcher.handleKey(.{ .symbol = '1', .text = "1" }));
    try testing.expect(launcher.handleKey(.{ .symbol = '+', .text = "+" }));
    try testing.expect(launcher.handleKey(.{ .symbol = '1', .text = "1" }));
    const shown = launcher.view().?;
    try testing.expectEqual(@as(usize, 1), shown.rows.len);
    try testing.expectEqualStrings("= 2", shown.rows[0].title);
    try testing.expect(launcher.handleKey(.{ .symbol = launcher_state.symbols.escape }));
    try testing.expect(launcher.view() == null);
}

test "enter on the calculator row asks for the answer to be copied" {
    var launcher = emptyLauncher();
    defer launcher.close();
    var config = schema.Config{};
    config.launcher.enabled = true;
    launcher.sync(&config);
    _ = launcher.command(.show);
    for ("2+3*4") |letter| _ = launcher.handleKey(.{ .symbol = letter, .text = &[_]u8{letter} });
    try testing.expect(launcher.handleKey(.{ .symbol = launcher_state.symbols.return_key }));
    try testing.expectEqualStrings("14", launcher.takeCopyRequest().?);
    try testing.expect(launcher.takeCopyRequest() == null);
}

test "a surface closed by the compositor closes the launcher" {
    var launcher = emptyLauncher();
    defer launcher.close();
    var config = schema.Config{};
    config.launcher.enabled = true;
    launcher.sync(&config);
    _ = launcher.command(.show);
    launcher.surfaceGone();
    try testing.expect(!launcher.is_open);
    try testing.expect(launcher.view() == null);
}

test "a click on the backdrop closes, on the panel does nothing" {
    var launcher = emptyLauncher();
    defer launcher.close();
    var config = schema.Config{};
    config.launcher.enabled = true;
    launcher.sync(&config);
    _ = launcher.command(.show);
    try testing.expect(!launcher.handlePointer(.{ .press = .panel }));
    try testing.expect(launcher.handlePointer(.{ .press = .outside }));
    try testing.expect(!launcher.is_open);
}

test "turning the launcher off closes it and frees the list" {
    var launcher = emptyLauncher();
    defer launcher.close();
    var config = schema.Config{};
    config.launcher.enabled = true;
    launcher.sync(&config);
    _ = launcher.command(.show);
    try testing.expect(launcher.index != null);
    config.launcher.enabled = false;
    launcher.sync(&config);
    try testing.expect(launcher.view() == null);
    try testing.expect(launcher.index == null);
}
