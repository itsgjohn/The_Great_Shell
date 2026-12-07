// SPDX-License-Identifier: GPL-3.0-or-later
//! What the dock's clicks do outside the dock: start an app from its desktop
//! entry, and keep the pins in their state file.

const std = @import("std");
const app_index = @import("../launcher/app_index.zig");
const app_launch = @import("../launcher/app_launch.zig");
const Entry = @import("../launcher/desktop_entry.zig").Entry;
const app_match = @import("app_match.zig");
const pin_store = @import("pin_store.zig");

/// The desktop entry whose id (without `.desktop`) is `key`, or null.
pub fn entryFor(apps: *const app_index.AppIndex, key: []const u8) ?Entry {
    for (apps.entries) |entry| {
        if (std.mem.eql(u8, app_match.stripDesktopSuffix(entry.id), key)) return entry;
    }
    return null;
}

/// Starts the app `key` names. Logs `dock: launch <key>`, or why it could
/// not start.
pub fn launch(allocator: std.mem.Allocator, apps: *const app_index.AppIndex, key: []const u8, terminal: []const u8, home: ?[]const u8) void {
    const entry = entryFor(apps, key) orelse {
        std.log.warn("dock: no desktop entry for {s}", .{key});
        return;
    };
    std.log.info("dock: launch {s}", .{key});
    app_launch.launch(allocator, entry, terminal, home) catch |err| {
        std.log.warn("dock: cannot launch {s}: {s}", .{ key, @errorName(err) });
    };
}

/// Writes `pins` to the state file under `state_home` (else `home`).
pub fn savePins(io: std.Io, allocator: std.mem.Allocator, pins: *const pin_store.Pins, state_home: ?[]const u8, home: ?[]const u8) void {
    var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = pin_store.filePath(&buffer, state_home, home) orelse {
        std.log.warn("dock: no place for the pins file", .{});
        return;
    };
    pin_store.save(io, allocator, path, pins) catch |err| {
        std.log.warn("dock: cannot write {s}: {s}", .{ path, @errorName(err) });
    };
}

test "an entry is found by its id without the suffix" {
    var index = app_index.AppIndex.init(std.testing.allocator);
    defer index.deinit();
    const entries = [_]Entry{.{ .id = "foot.desktop", .name = "Foot", .exec = "foot" }};
    index.entries = &entries;
    defer index.entries = &.{};
    try std.testing.expectEqualStrings("Foot", entryFor(&index, "foot").?.name);
    try std.testing.expect(entryFor(&index, "foot.desktop") == null);
}
