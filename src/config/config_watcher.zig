// SPDX-License-Identifier: GPL-3.0-or-later
//! Watches the config directory with inotify so edits to `shell.conf` reload
//! the shell at once. The directory is watched, not the file, because editors
//! save by writing a new file and renaming it over the old one, which would
//! leave a watch on the file pointing at nothing.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const config_path = @import("config_path.zig");

const watched_events: u32 = linux.IN.CLOSE_WRITE | linux.IN.MOVED_TO | linux.IN.CREATE |
    linux.IN.DELETE | linux.IN.MOVED_FROM;
/// Room for a burst of events; each is a header plus a file name.
const event_buffer_bytes = 4096;
const max_directory_bytes = 512;

/// An inotify descriptor watching one config directory.
pub const ConfigWatcher = struct {
    inotify_fd: posix.fd_t,

    /// Starts watching `directory`. Returns null (after one info line) when
    /// that cannot be done, for example because the directory does not exist
    /// yet; the `reload` command still works then. Call `deinit` when done.
    pub fn init(directory: []const u8) ?ConfigWatcher {
        var directory_z: [max_directory_bytes + 1]u8 = undefined;
        if (directory.len > max_directory_bytes) {
            std.log.info("config: directory path too long, not watching for changes", .{});
            return null;
        }
        @memcpy(directory_z[0..directory.len], directory);
        directory_z[directory.len] = 0;
        const path_z: [*:0]const u8 = @ptrCast(&directory_z);

        const created = linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC);
        if (linux.errno(created) != .SUCCESS) {
            std.log.info("config: cannot watch for changes: inotify unavailable", .{});
            return null;
        }
        const inotify_fd: posix.fd_t = @intCast(created);
        const added = linux.inotify_add_watch(inotify_fd, path_z, watched_events);
        if (linux.errno(added) != .SUCCESS) {
            std.log.info("config: not watching {s} (no such directory)", .{directory});
            _ = linux.close(inotify_fd);
            return null;
        }
        return .{ .inotify_fd = inotify_fd };
    }

    /// Like `init`, but first creates `directory` (and its parents) when it
    /// is missing. On a fresh system `~/.config/ryoku` does not exist yet;
    /// without this, a config written later (by `preset apply`, the settings
    /// window or an editor) would never be noticed until a restart.
    pub fn initCreating(io: std.Io, directory: []const u8) ?ConfigWatcher {
        std.Io.Dir.cwd().createDirPath(io, directory) catch |err| {
            std.log.info("config: cannot create {s} ({s}), not watching for changes", .{ directory, @errorName(err) });
            return null;
        };
        return init(directory);
    }

    /// Stops watching and closes the descriptor.
    pub fn deinit(self: *ConfigWatcher) void {
        _ = linux.close(self.inotify_fd);
    }

    /// The descriptor to give to `poll`; it is readable when events wait.
    pub fn fd(self: *const ConfigWatcher) posix.fd_t {
        return self.inotify_fd;
    }

    /// Reads every pending event and says whether any of them concerned
    /// `shell.conf`, so a burst of events causes one reload.
    pub fn drain(self: *ConfigWatcher) bool {
        return self.drainFor(config_path.config_file_name);
    }

    /// Like `drain`, for events that concern the file called `file_name`;
    /// lets other watchers (the palette file) reuse this type.
    pub fn drainFor(self: *ConfigWatcher, file_name: []const u8) bool {
        var buffer: [event_buffer_bytes]u8 align(@alignOf(linux.inotify_event)) = undefined;
        var config_changed = false;
        while (true) {
            const count = linux.read(self.inotify_fd, &buffer, buffer.len);
            switch (linux.errno(count)) {
                .SUCCESS => {},
                .INTR => continue,
                // .AGAIN means nothing is left; any other error ends the drain too.
                else => return config_changed,
            }
            if (count == 0) return config_changed;
            if (eventsMention(buffer[0..count], file_name)) config_changed = true;
        }
    }
};

// Walks the packed events in `bytes` looking for `wanted_name`.
fn eventsMention(bytes: []const u8, wanted_name: []const u8) bool {
    var offset: usize = 0;
    while (offset + @sizeOf(linux.inotify_event) <= bytes.len) {
        const event: *const linux.inotify_event = @ptrCast(@alignCast(bytes.ptr + offset));
        const name = event.getName();
        if (name) |file_name| {
            if (std.mem.eql(u8, file_name, wanted_name)) return true;
        }
        offset += @sizeOf(linux.inotify_event) + event.len;
    }
    return false;
}

test "writing shell.conf is reported once and then drained" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var directory_buffer: [128]u8 = undefined;
    const directory = try std.fmt.bufPrint(&directory_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var watcher = ConfigWatcher.init(directory) orelse return error.WatchFailed;
    defer watcher.deinit();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "shell.conf", .data = "[bar]\n" });

    try std.testing.expect(watcher.drain());
    try std.testing.expect(!watcher.drain());
}

test "drainFor reports only the file asked for" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var directory_buffer: [128]u8 = undefined;
    const directory = try std.fmt.bufPrint(&directory_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var watcher = ConfigWatcher.init(directory) orelse return error.WatchFailed;
    defer watcher.deinit();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "colors.json", .data = "{}" });

    try std.testing.expect(watcher.drainFor("colors.json"));
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "other.json", .data = "{}" });
    try std.testing.expect(!watcher.drainFor("colors.json"));
}

test "an unrelated file is not reported" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var directory_buffer: [128]u8 = undefined;
    const directory = try std.fmt.bufPrint(&directory_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    var watcher = ConfigWatcher.init(directory) orelse return error.WatchFailed;
    defer watcher.deinit();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "notes.txt", .data = "x" });

    try std.testing.expect(!watcher.drain());
}

test "a missing directory gives no watcher" {
    try std.testing.expect(ConfigWatcher.init(".zig-cache/tmp/does-not-exist-ever") == null);
}

test "initCreating makes a missing directory and then sees shell.conf written there" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var directory_buffer: [128]u8 = undefined;
    // Two levels deep, like ~/.config/ryoku when ~/.config is missing too.
    const directory = try std.fmt.bufPrint(&directory_buffer, ".zig-cache/tmp/{s}/config/ryoku", .{tmp.sub_path});
    var watcher = ConfigWatcher.initCreating(std.testing.io, directory) orelse return error.WatchFailed;
    defer watcher.deinit();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config/ryoku/shell.conf", .data = "[bar]\n" });

    try std.testing.expect(watcher.drain());
}
