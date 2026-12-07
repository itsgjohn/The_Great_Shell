// SPDX-License-Identifier: GPL-3.0-or-later
//! Tells the loop when a backlight's level may have changed, with no polling
//! timer. Two ways, because neither covers both cases:
//!  - inotify `IN_MODIFY` on `brightness` sees writes made through the
//!    file, which is how a fake folder in a check changes. The kernel does
//!    not raise it when the driver moves the level itself.
//!  - A real backlight announces its own changes by waking `poll` with
//!    `POLLPRI` on `actual_brightness` (after the file was read once). A
//!    plain file never does, so the fake folder simply has no such file.
//! Either way the caller then reads the level; a spurious wake costs one read.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const Backlight = @import("backlight.zig").Backlight;
const poll_slot = @import("../loop/poll_slot.zig");

const watched_events: u32 = linux.IN.MODIFY;
const event_buffer_bytes = 512;
const path_bytes = 512;
const read_buffer_bytes = 32;
const sysfs_notify_file = "actual_brightness";
const changed_events: i16 = posix.POLL.PRI | posix.POLL.ERR | posix.POLL.IN;

/// How many poll slots a watcher fills.
pub const slot_count = 2;

/// The descriptors that say a backlight changed.
pub const BacklightWatcher = struct {
    inotify_fd: posix.fd_t,
    /// The sysfs file that raises POLLPRI; null for a folder without one.
    notify_file: ?std.Io.File,

    /// Starts watching `backlight`. Null when inotify is unavailable or the
    /// brightness file is missing. Stop it with `close`.
    pub fn open(io: std.Io, backlight: *const Backlight) ?BacklightWatcher {
        var path_buffer: [path_bytes]u8 = undefined;
        const level_path = backlight.filePath(&path_buffer, "brightness") catch return null;
        const inotify_fd = addWatch(level_path) orelse return null;
        var watcher = BacklightWatcher{ .inotify_fd = inotify_fd, .notify_file = null };
        const notify_path = backlight.filePath(&path_buffer, sysfs_notify_file) catch return watcher;
        // A missing file is normal for a fake folder; only inotify then.
        watcher.notify_file = std.Io.Dir.cwd().openFile(io, notify_path, .{}) catch null;
        watcher.rearm();
        return watcher;
    }

    /// Stops watching and closes the descriptors.
    pub fn close(self: *BacklightWatcher, io: std.Io) void {
        _ = linux.close(self.inotify_fd);
        if (self.notify_file) |file| file.close(io);
        self.notify_file = null;
    }

    /// Fills the two poll slots (the second stays empty without a sysfs file).
    pub fn setPollFds(self: *const BacklightWatcher, slots: *[slot_count]posix.pollfd) void {
        slots[0] = .{ .fd = self.inotify_fd, .events = posix.POLL.IN, .revents = 0 };
        slots[1] = poll_slot.empty;
        const file = self.notify_file orelse return;
        slots[1] = .{ .fd = file.handle, .events = posix.POLL.PRI | posix.POLL.ERR, .revents = 0 };
    }

    /// Reads away what woke the slots; true when the level may have changed.
    pub fn takeChanged(self: *BacklightWatcher, slots: *const [slot_count]posix.pollfd) bool {
        var changed = false;
        if (slots[0].revents != 0) {
            self.drainInotify();
            changed = true;
        }
        if (slots[1].revents & changed_events != 0) {
            self.rearm();
            changed = true;
        }
        return changed;
    }

    // sysfs wakes `poll` again only after the file was read from the start.
    fn rearm(self: *BacklightWatcher) void {
        const file = self.notify_file orelse return;
        var buffer: [read_buffer_bytes]u8 = undefined;
        // The text is not needed; reading is what re-arms the notification.
        _ = linux.pread(file.handle, &buffer, buffer.len, 0);
    }

    fn drainInotify(self: *BacklightWatcher) void {
        var buffer: [event_buffer_bytes]u8 align(@alignOf(linux.inotify_event)) = undefined;
        while (true) {
            const count = linux.read(self.inotify_fd, &buffer, buffer.len);
            switch (linux.errno(count)) {
                .SUCCESS => {},
                .INTR => continue,
                // .AGAIN means nothing is left.
                else => return,
            }
            if (count == 0) return;
        }
    }
};

fn addWatch(path: []const u8) ?posix.fd_t {
    var path_z: [path_bytes + 1]u8 = undefined;
    if (path.len > path_bytes) return null;
    @memcpy(path_z[0..path.len], path);
    path_z[path.len] = 0;
    const created = linux.inotify_init1(linux.IN.NONBLOCK | linux.IN.CLOEXEC);
    if (linux.errno(created) != .SUCCESS) return null;
    const inotify_fd: posix.fd_t = @intCast(created);
    const added = linux.inotify_add_watch(inotify_fd, @ptrCast(&path_z), watched_events);
    if (linux.errno(added) == .SUCCESS) return inotify_fd;
    _ = linux.close(inotify_fd);
    return null;
}

test "writing the brightness file wakes the watcher once" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(std.testing.io, "panel");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "panel/brightness", .data = "10\n" });
    var directory_buffer: [128]u8 = undefined;
    const directory = try std.fmt.bufPrint(&directory_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const backlight = Backlight.at(directory, "panel").?;
    var watcher = BacklightWatcher.open(std.testing.io, &backlight) orelse return error.WatchFailed;
    defer watcher.close(std.testing.io);
    var slots: [slot_count]posix.pollfd = undefined;

    watcher.setPollFds(&slots);
    try std.testing.expectEqual(poll_slot.unused_fd, slots[1].fd);
    _ = try posix.poll(slots[0..1], 0);
    try std.testing.expect(!watcher.takeChanged(&slots));

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "panel/brightness", .data = "20\n" });
    _ = try posix.poll(slots[0..1], 0);
    try std.testing.expect(watcher.takeChanged(&slots));
    _ = try posix.poll(slots[0..1], 0);
    try std.testing.expect(!watcher.takeChanged(&slots));
}

test "a missing brightness file gives no watcher" {
    const backlight = Backlight.at(".zig-cache/tmp/no-such-backlights", "panel").?;
    try std.testing.expect(BacklightWatcher.open(std.testing.io, &backlight) == null);
}
