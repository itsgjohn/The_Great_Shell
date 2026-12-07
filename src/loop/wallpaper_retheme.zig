// SPDX-License-Identifier: GPL-3.0-or-later
//! Makes the theme colours from the wallpaper: runs `matugen` on the picture
//! in a child (so the loop never waits), maps its JSON to the palette file
//! with `matugen_colors.zig` and writes `[theme] colors_file` through a
//! temporary file and a rename. The theme source's watcher then repaints the
//! shell. A missing or failing matugen is logged once and the theme stays.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const monotonic = @import("../anim/monotonic.zig");
const colors_path = @import("../theme_file/colors_path.zig");
const matugen_colors = @import("../wallpaper/matugen_colors.zig");
const retheme_child = @import("../wallpaper/retheme_child.zig");
const poll_slot = @import("poll_slot.zig");

const max_path_bytes = 512;
const temporary_suffix = ".new";

/// One matugen run at a time; a newer wallpaper replaces a running one.
pub const Retheme = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    environment: colors_path.Environment,
    child: ?retheme_child.Child = null,
    /// Where the palette goes, fixed when the run starts.
    target_buffer: [max_path_bytes]u8 = undefined,
    target_length: usize = 0,

    /// Nothing runs until `start`.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: colors_path.Environment) Retheme {
        return .{ .io = io, .allocator = allocator, .environment = environment };
    }

    /// Kills a running matugen.
    pub fn close(self: *Retheme) void {
        const child = self.child orelse return;
        child.cancel();
        self.child = null;
    }

    /// Starts matugen on `picture`, replacing a run in progress. The colours
    /// go to `colors_override` (the config's `colors_file`) or the default
    /// place. Failure to start is logged and leaves the theme alone.
    pub fn start(self: *Retheme, picture: []const u8, mode: schema.MatugenMode, colors_override: []const u8) void {
        self.close();
        const target = colors_path.resolve(&self.target_buffer, colors_override, self.environment) catch null orelse {
            return std.log.warn("wallpaper: retheme failed (no place for the colours file)", .{});
        };
        self.target_length = target.len;
        const arguments = [_][]const u8{ "matugen", "image", picture, "--mode", @tagName(mode), "--json", "hex", "--dry-run", "--quiet" };
        self.child = retheme_child.Child.start(self.allocator, &arguments, monotonic.nowMs()) catch |err| {
            return std.log.warn("wallpaper: retheme failed ({s})", .{@errorName(err)});
        };
    }

    /// Puts the child's pipe in `slot`; returns the `poll` timeout.
    pub fn setPollFd(self: *const Retheme, slot: *posix.pollfd) i32 {
        slot.* = poll_slot.empty;
        const child = self.child orelse return poll_slot.wait_forever;
        slot.fd = child.output_fd;
        return child.timeLeftMs(monotonic.nowMs());
    }

    /// Reads output, finishes a run that ended and gives up on one past its
    /// deadline.
    pub fn process(self: *Retheme, slot: posix.pollfd) void {
        const child = &(self.child orelse return);
        if (slot.revents != 0) {
            switch (child.readReady()) {
                .more => {},
                .finished => return self.finish(),
                .too_long => return self.giveUp("matugen printed too much"),
            }
        }
        if (child.timeLeftMs(monotonic.nowMs()) == 0) self.giveUp("matugen took too long");
    }

    fn giveUp(self: *Retheme, reason: []const u8) void {
        self.close();
        std.log.warn("wallpaper: retheme failed ({s})", .{reason});
    }

    fn finish(self: *Retheme) void {
        const child = &(self.child orelse return);
        const outcome = child.finish();
        defer self.child = null;
        if (outcome == .failed) return std.log.warn("wallpaper: retheme failed (matugen is missing or exited with an error)", .{});
        const palette = matugen_colors.fromMatugen(self.allocator, child.printed()) catch |err| {
            return std.log.warn("wallpaper: retheme failed ({s})", .{@errorName(err)});
        };
        defer self.allocator.free(palette.text);
        const target = self.target_buffer[0..self.target_length];
        self.write(target, palette.text) catch |err| {
            return std.log.warn("wallpaper: retheme failed (cannot write {s}: {s})", .{ target, @errorName(err) });
        };
        std.log.info("wallpaper: retheme done ({d} roles)", .{palette.role_count});
    }

    // Temporary file and rename, so the watcher never reads half a file.
    fn write(self: *Retheme, target: []const u8, text: []const u8) !void {
        const cwd = std.Io.Dir.cwd();
        if (std.fs.path.dirname(target)) |directory| try cwd.createDirPath(self.io, directory);
        var temporary_buffer: [max_path_bytes + temporary_suffix.len]u8 = undefined;
        const temporary = try std.fmt.bufPrint(&temporary_buffer, "{s}{s}", .{ target, temporary_suffix });
        try cwd.writeFile(self.io, .{ .sub_path = temporary, .data = text });
        try std.Io.Dir.rename(cwd, temporary, cwd, target, self.io);
    }
};

test "a retheme with nothing started has no pipe and waits forever" {
    var retheme = Retheme.init(std.testing.io, std.testing.allocator, .{});
    var slot: posix.pollfd = undefined;
    try std.testing.expectEqual(poll_slot.wait_forever, retheme.setPollFd(&slot));
    try std.testing.expectEqual(poll_slot.unused_fd, slot.fd);
    retheme.close();
}
