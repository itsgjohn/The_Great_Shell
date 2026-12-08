// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the generated palette file into the loop. While `[theme] source =
//! matugen` it watches the file's directory, reads the file when it changes
//! and hands the bars the palette: the config's colours with the file's on
//! top, except roles the config set by hand. With `source = static` it opens
//! and reads nothing.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const ConfigWatcher = @import("../config/config_watcher.zig").ConfigWatcher;
const colors_path = @import("../theme_file/colors_path.zig");
const colors_reader = @import("../theme_file/colors_reader.zig");
const poll_slot = @import("poll_slot.zig");

const log = std.log.scoped(.theme);

/// Largest palette file we read; anything bigger is rejected.
const max_file_bytes = 64 * 1024;
const max_path_bytes = 512;

/// The palette file as a loop source (see `sources.zig`).
pub const ThemeSource = struct {
    /// Poll slots this source needs: the inotify descriptor.
    pub const slot_count = 1;

    io: std.Io,
    allocator: std.mem.Allocator,
    environment: colors_path.Environment,
    /// Null while the source is static or there is no place for the file.
    watcher: ?ConfigWatcher = null,
    path_buffer: [max_path_bytes]u8 = undefined,
    path_length: usize = 0,
    /// The config's own colours and which of them it set by hand.
    base: theme.Palette = .{},
    pinned: theme.RoleSet = .empty,
    /// What the last good read of the file set.
    overrides: colors_reader.Overrides = .{},
    /// Why the last read failed, so the same failure is logged once.
    last_failure: ?[]const u8 = null,

    /// A closed source; `sync` opens it when the config asks for matugen.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: colors_path.Environment) ThemeSource {
        return .{ .io = io, .allocator = allocator, .environment = environment };
    }

    /// Starts or stops following the file to match `config`, and reads it.
    pub fn sync(self: *ThemeSource, config: *const schema.Config) void {
        self.close();
        if (config.theme.source != .matugen) return;
        self.base = config.theme.palette;
        self.pinned = config.theme.pinned_roles;
        const resolved = colors_path.resolve(&self.path_buffer, config.theme.colors_file.slice(), self.environment) catch null orelse {
            log.warn("theme: no place for the palette file, keeping colours", .{});
            return;
        };
        self.path_length = resolved.len;
        const parts = colors_path.split(resolved);
        // Created when missing, so matugen writing the file later is still seen.
        self.watcher = ConfigWatcher.initCreating(self.io, parts.directory);
        // The result matters only to `process`; at sync `show` follows anyway.
        _ = self.readFile();
    }

    /// Stops watching and forgets what the file set.
    pub fn close(self: *ThemeSource) void {
        if (self.watcher) |*open_watcher| open_watcher.deinit();
        self.watcher = null;
        self.path_length = 0;
        self.overrides = .{};
        self.last_failure = null;
    }

    /// Points the slot at the watch, or at nothing; sets no timeout.
    pub fn setPollFds(self: *ThemeSource, slots: *[slot_count]posix.pollfd) i32 {
        slots[0].fd = if (self.watcher) |open_watcher| open_watcher.fd() else poll_slot.unused_fd;
        return poll_slot.wait_forever;
    }

    /// Re-reads the file when the watch saw it change; true when the bars
    /// should be shown the new palette.
    pub fn process(self: *ThemeSource, slots: *const [slot_count]posix.pollfd) bool {
        if (slots[0].revents == 0) return false;
        const open_watcher = if (self.watcher) |*watcher| watcher else return false;
        const parts = colors_path.split(self.path());
        if (!open_watcher.drainFor(parts.name)) return false;
        return self.readFile();
    }

    /// Hands the bars the palette, when the file is being followed and has
    /// set something.
    pub fn show(self: *const ThemeSource, bars: *BarSet) void {
        if (self.watcher == null and self.path_length == 0) return;
        bars.showPalette(self.palette());
    }

    /// The colours to draw with: the config's, the file's on top, then the
    /// config's pinned roles again (they were never overwritten).
    pub fn palette(self: *const ThemeSource) theme.Palette {
        var result = self.base;
        self.overrides.applyTo(&result, self.pinned);
        return result;
    }

    fn path(self: *const ThemeSource) []const u8 {
        return self.path_buffer[0..self.path_length];
    }

    // Reads the file into `overrides`. On any failure the old overrides stay,
    // the reason is logged once and false is returned.
    fn readFile(self: *ThemeSource) bool {
        const file_path = self.path();
        const text = std.Io.Dir.cwd().readFileAlloc(self.io, file_path, self.allocator, .limited(max_file_bytes)) catch |err| {
            self.failed(file_path, @errorName(err));
            return false;
        };
        defer self.allocator.free(text);
        const read = colors_reader.parse(self.allocator, text) catch |err| {
            self.failed(file_path, @errorName(err));
            return false;
        };
        self.overrides = read;
        self.last_failure = null;
        log.info("theme: {d} role(s) from {s}", .{ read.count(), file_path });
        return true;
    }

    fn failed(self: *ThemeSource, file_path: []const u8, reason: []const u8) void {
        const same_as_before = if (self.last_failure) |before| std.mem.eql(u8, before, reason) else false;
        if (same_as_before) return;
        self.last_failure = reason;
        log.warn("theme: cannot read {s} ({s}), keeping colours", .{ file_path, reason });
    }
};

// A config that follows a palette file inside a fresh temporary directory.
const TestSetup = struct {
    tmp: std.testing.TmpDir,
    config: schema.Config = .{},

    // Fills `setup` in place: the config holds a copy of the file path, so
    // only `tmp` has to stay where it is.
    fn init(setup: *TestSetup) !void {
        setup.* = .{ .tmp = std.testing.tmpDir(.{}) };
        var file_buffer: [128]u8 = undefined;
        const file = try std.fmt.bufPrint(&file_buffer, ".zig-cache/tmp/{s}/colors.json", .{setup.tmp.sub_path});
        setup.config.theme.source = .matugen;
        setup.config.theme.colors_file = try schema.Path.of(file);
    }

    fn write(setup: *TestSetup, text: []const u8) !void {
        try setup.tmp.dir.writeFile(std.testing.io, .{ .sub_path = "colors.json", .data = text });
    }
};

test "the file's colours are used and the config's pinned roles win" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.tmp.cleanup();
    try setup.write("{\"surfaceContainer\": \"#108040\", \"primary\": \"#203040\"}");
    const pinned_colour = theme.Rgb{ .red = 9, .green = 9, .blue = 9 };
    setup.config.theme.palette.primary = pinned_colour;
    setup.config.theme.pinned_roles.set(theme.Palette.roleIndex("primary").?);
    var source = ThemeSource.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();

    source.sync(&setup.config);

    try std.testing.expectEqual(@as(u32, 0x108040), source.palette().surface_container.toXrgb());
    try std.testing.expectEqual(pinned_colour, source.palette().primary);
}

test "a changed file is picked up and a broken one keeps the colours" {
    // This test makes the code warn on purpose; hide the expected warning so
    // test output stays empty unless something is really wrong.
    const saved_log_level = std.testing.log_level;
    std.testing.log_level = .err;
    defer std.testing.log_level = saved_log_level;
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.tmp.cleanup();
    try setup.write("{\"surfaceContainer\": \"#108040\"}");
    var source = ThemeSource.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();
    source.sync(&setup.config);
    var slots: [ThemeSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    _ = source.setPollFds(&slots);
    slots[0].revents = posix.POLL.IN;

    try setup.write("{\"surfaceContainer\": \"#402010\"}");
    try std.testing.expect(source.process(&slots));
    try std.testing.expectEqual(@as(u32, 0x402010), source.palette().surface_container.toXrgb());

    try setup.write("{\"surfaceContainer\": \"#10");
    try std.testing.expect(!source.process(&slots));
    try std.testing.expectEqual(@as(u32, 0x402010), source.palette().surface_container.toXrgb());
}

test "a missing file gives the default colours" {
    // This test makes the code warn on purpose; hide the expected warning so
    // test output stays empty unless something is really wrong.
    const saved_log_level = std.testing.log_level;
    std.testing.log_level = .err;
    defer std.testing.log_level = saved_log_level;
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.tmp.cleanup();
    var source = ThemeSource.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();

    source.sync(&setup.config);

    const defaults = theme.Palette{};
    try std.testing.expectEqual(defaults.surface_container, source.palette().surface_container);
}

test "a static theme opens nothing" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.tmp.cleanup();
    try setup.write("{\"surfaceContainer\": \"#108040\"}");
    setup.config.theme.source = .static;
    var source = ThemeSource.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();
    var slots: [ThemeSource.slot_count]posix.pollfd = @splat(poll_slot.empty);

    source.sync(&setup.config);

    try std.testing.expect(source.watcher == null);
    _ = source.setPollFds(&slots);
    try std.testing.expectEqual(poll_slot.unused_fd, slots[0].fd);
}
