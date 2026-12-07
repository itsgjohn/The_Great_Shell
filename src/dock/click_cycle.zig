// SPDX-License-Identifier: GPL-3.0-or-later
//! Which window a left click on a running app's icon should activate. The
//! first click goes to the most recently active window; while one of the
//! app's windows already has focus, each further click moves to the next one.

const std = @import("std");

/// One window of an app, as the click rule sees it.
pub const WindowRef = struct {
    id: u32,
    /// Larger is more recent; zero means never active.
    last_active: u64 = 0,
    activated: bool = false,
};

/// The id of the window to activate among `windows` (in the stable order the
/// dock lists them), or null when there are none.
pub fn nextWindow(windows: []const WindowRef) ?u32 {
    if (windows.len == 0) return null;
    for (windows, 0..) |window, index| {
        if (window.activated) return windows[(index + 1) % windows.len].id;
    }
    return mostRecent(windows);
}

fn mostRecent(windows: []const WindowRef) u32 {
    var best = windows[0];
    for (windows[1..]) |window| {
        if (window.last_active > best.last_active) best = window;
    }
    return best.id;
}

test "no windows gives nothing" {
    try std.testing.expectEqual(@as(?u32, null), nextWindow(&.{}));
}

test "an unfocused app gets its most recent window" {
    const windows = [_]WindowRef{ .{ .id = 1, .last_active = 5 }, .{ .id = 2, .last_active = 9 }, .{ .id = 3, .last_active = 2 } };
    try std.testing.expectEqual(@as(?u32, 2), nextWindow(&windows));
}

test "windows never active fall back to the first" {
    const windows = [_]WindowRef{ .{ .id = 7 }, .{ .id = 8 } };
    try std.testing.expectEqual(@as(?u32, 7), nextWindow(&windows));
}

test "a focused app cycles to the next window and wraps" {
    var windows = [_]WindowRef{ .{ .id = 1, .last_active = 1 }, .{ .id = 2, .last_active = 3, .activated = true }, .{ .id = 3, .last_active = 2 } };
    try std.testing.expectEqual(@as(?u32, 3), nextWindow(&windows));
    windows[1].activated = false;
    windows[2].activated = true;
    try std.testing.expectEqual(@as(?u32, 1), nextWindow(&windows));
}

test "a single focused window is activated again" {
    const windows = [_]WindowRef{.{ .id = 4, .activated = true }};
    try std.testing.expectEqual(@as(?u32, 4), nextWindow(&windows));
}
