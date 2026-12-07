// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the wallpaper into the loop. It waits on nothing (no poll slot):
//! the wallpaper changes only when the config does or a client sends
//! `wallpaper set`, so this source loads the remembered choices at `sync`,
//! answers the `wallpaper` command and hands the panel what to show.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const protocol = @import("../ipc/protocol.zig");
const decode = @import("../image/decode.zig");
const wallpaper_panel = @import("../wallpaper/wallpaper_panel.zig");
const wallpaper_state = @import("../wallpaper/wallpaper_state.zig");
const poll_slot = @import("poll_slot.zig");
const colors_path = @import("../theme_file/colors_path.zig");
const Retheme = @import("wallpaper_retheme.zig").Retheme;

const max_state_path_bytes = 512;
const usage_message = "usage: wallpaper set <absolute path> [output] | wallpaper get [output]";
const none_reply = "none\n";

/// The words after `wallpaper`.
const Verb = enum { set, get };

/// The wallpaper as a loop source (see `sources.zig`).
pub const WallpaperSource = struct {
    /// Poll slots this source needs: matugen's output pipe.
    pub const slot_count = 1;

    io: std.Io,
    allocator: std.mem.Allocator,
    environment: wallpaper_state.Environment,
    settings: schema.Wallpaper = .{},
    /// The pictures `wallpaper set` chose, as last read or written.
    chosen: wallpaper_state.Table = .{},
    state_path_buffer: [max_state_path_bytes]u8 = undefined,
    state_path_length: usize = 0,
    reply_buffer: [protocol.max_reply_length]u8 = undefined,
    /// Makes the theme colours from a new wallpaper when `[wallpaper] retheme` is on.
    retheme: Retheme,
    /// The config's `[theme] colors_file`, where the colours go.
    colors_file: schema.Path = .{},

    /// A source that shows nothing until `sync` finds the wallpaper enabled.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: wallpaper_state.Environment, theme_environment: colors_path.Environment) WallpaperSource {
        return .{
            .io = io,
            .allocator = allocator,
            .environment = environment,
            .retheme = Retheme.init(io, allocator, theme_environment),
        };
    }

    /// Follows the config; when the wallpaper is on, reads the remembered
    /// choices. While it is off nothing is read.
    pub fn sync(self: *WallpaperSource, config: *const schema.Config) void {
        self.settings = config.wallpaper;
        self.colors_file = config.theme.colors_file;
        if (!self.settings.retheme or !self.settings.enabled) self.retheme.close();
        self.chosen = .{};
        self.state_path_length = 0;
        if (!self.settings.enabled) return;
        const resolved = wallpaper_state.resolvePath(&self.state_path_buffer, self.environment) catch null orelse {
            std.log.warn("wallpaper: no place for the state file, choices will not be remembered", .{});
            return;
        };
        self.state_path_length = resolved.len;
        self.chosen = wallpaper_state.load(self.io, self.allocator, resolved) catch |err| {
            std.log.warn("wallpaper: cannot read {s} ({s})", .{ resolved, @errorName(err) });
            return;
        };
    }

    /// Stops a matugen run in progress.
    pub fn close(self: *WallpaperSource) void {
        self.retheme.close();
    }

    /// Polls matugen's output pipe while it runs, with its deadline.
    pub fn setPollFds(self: *WallpaperSource, slots: *[slot_count]posix.pollfd) i32 {
        return self.retheme.setPollFd(&slots[0]);
    }

    /// Collects matugen's output. The palette file is written; the theme
    /// source's watcher repaints, so the bars need nothing from here.
    pub fn process(self: *WallpaperSource, slots: *const [slot_count]posix.pollfd) bool {
        self.retheme.process(slots[0]);
        return false;
    }

    /// Hands the panel what to show, or removes the wallpaper when it is off.
    pub fn show(self: *const WallpaperSource, bars: *BarSet) void {
        bars.overlays.wallpaper.show(bars.allocator, self.io, bars.connection, self.wanted(), bars.animation);
    }

    /// Answers `wallpaper <verb> ...`. `first` and `second` are the words
    /// after the verb. The reply lives in this source until the next call.
    pub fn reply(self: *WallpaperSource, bars: *BarSet, verb_word: ?[]const u8, first: ?[]const u8, second: ?[]const u8) []const u8 {
        const word = verb_word orelse return self.fail(usage_message);
        const verb = std.meta.stringToEnum(Verb, word) orelse return self.fail(usage_message);
        if (!self.settings.enabled) return self.fail("the wallpaper is off ([wallpaper] enabled = false)");
        return switch (verb) {
            .set => self.set(bars, first, second),
            .get => self.get(bars, first),
        };
    }

    fn wanted(self: *const WallpaperSource) ?wallpaper_panel.Wanted {
        if (!self.settings.enabled) return null;
        return .{ .fill = self.settings.fill, .config_path = self.settings.path, .chosen = self.chosen };
    }

    // Decodes `path` first, so a bad file is refused with the old wallpaper
    // untouched; the panel then reuses the decoded picture.
    fn set(self: *WallpaperSource, bars: *BarSet, path_word: ?[]const u8, output: ?[]const u8) []const u8 {
        const path = path_word orelse return self.fail(usage_message);
        if (!std.fs.path.isAbsolute(path)) return self.fail("the path must be absolute");
        if (output) |name| {
            if (!hasOutput(bars, name)) return self.fail("no such output");
        }
        const image = decode.decodeFile(self.io, bars.allocator, path) catch |err| {
            std.log.warn("wallpaper: cannot load {s} ({s})", .{ path, @errorName(err) });
            return self.fail(@errorName(err));
        };
        var next = self.chosen;
        const chosen = if (output) |name| next.setOutput(name, path) else next.setAll(path);
        chosen catch |err| {
            var unused = image;
            unused.deinit(bars.allocator);
            return self.fail(@errorName(err));
        };
        self.chosen = next;
        self.remember();
        bars.overlays.wallpaper.stage(path, image);
        self.show(bars);
        if (self.settings.retheme) self.retheme.start(path, self.settings.matugen_mode, self.colors_file.slice());
        return self.okReply();
    }

    fn get(self: *WallpaperSource, bars: *BarSet, output: ?[]const u8) []const u8 {
        if (output) |name| {
            if (!hasOutput(bars, name)) return self.fail("no such output");
        }
        const current = self.wanted().?;
        const path = current.pathFor(output orelse wallpaper_state.all_outputs);
        if (path.len == 0) return none_reply;
        return std.fmt.bufPrint(&self.reply_buffer, "{s}\n", .{path}) catch self.fail("path too long");
    }

    // Writes the choices to the state file; a failure is logged and the
    // choice still applies until the next restart.
    fn remember(self: *WallpaperSource) void {
        if (self.state_path_length == 0) return;
        const path = self.state_path_buffer[0..self.state_path_length];
        wallpaper_state.save(self.io, self.allocator, path, &self.chosen) catch |err| {
            std.log.warn("wallpaper: cannot write {s} ({s})", .{ path, @errorName(err) });
        };
    }

    fn okReply(self: *WallpaperSource) []const u8 {
        return protocol.okReply(&self.reply_buffer) catch unreachable;
    }

    fn fail(self: *WallpaperSource, message: []const u8) []const u8 {
        return protocol.errorReply(&self.reply_buffer, message) catch unreachable;
    }
};

fn hasOutput(bars: *const BarSet, name: []const u8) bool {
    for (0..bars.connection.outputCount()) |index| {
        const known = bars.connection.outputName(index) orelse continue;
        if (std.mem.eql(u8, known, name)) return true;
    }
    return false;
}

test "a source with the wallpaper off holds no choices" {
    var source = WallpaperSource.init(std.testing.io, std.testing.allocator, .{}, .{});
    var config = schema.Config{};
    source.sync(&config);
    try std.testing.expect(source.wanted() == null);
    try std.testing.expectEqual(@as(usize, 0), source.chosen.len);
    try std.testing.expectEqual(@as(usize, 1), WallpaperSource.slot_count);
}

test "an enabled source offers the config's picture and fill" {
    // A folder that does not exist: no state file, and nothing to warn about.
    var source = WallpaperSource.init(std.testing.io, std.testing.allocator, .{ .state_home = ".zig-cache/tmp/no-wallpaper-state" }, .{});
    var config = schema.Config{};
    config.wallpaper.enabled = true;
    config.wallpaper.fill = .tile;
    config.wallpaper.path = try schema.Path.of("/pics/a.png");
    source.sync(&config);
    const wanted = source.wanted().?;
    try std.testing.expectEqual(schema.WallpaperFill.tile, wanted.fill);
    try std.testing.expectEqualStrings("/pics/a.png", wanted.pathFor("DP-1"));
}

test "the source remembers choices through the state file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var directory_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const state_home = try std.fmt.bufPrint(&directory_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var table = wallpaper_state.Table{};
    try table.setAll("/pics/saved.png");
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const state_path = (try wallpaper_state.resolvePath(&path_buffer, .{ .state_home = state_home })).?;
    try wallpaper_state.save(std.testing.io, std.testing.allocator, state_path, &table);

    var source = WallpaperSource.init(std.testing.io, std.testing.allocator, .{ .state_home = state_home }, .{});
    var config = schema.Config{};
    config.wallpaper.enabled = true;
    config.wallpaper.path = try schema.Path.of("/pics/config.png");
    source.sync(&config);
    try std.testing.expectEqualStrings("/pics/saved.png", source.wanted().?.pathFor("DP-1"));
}
