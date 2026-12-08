// SPDX-License-Identifier: GPL-3.0-or-later
//! Where on an output the desktop clock sits: which edges its surface
//! sticks to and how far from them. A surface with no anchor on an axis is
//! centred on it by the compositor.

const std = @import("std");
const schema = @import("../config/schema.zig");
const layer_surface = @import("../wayland/layer_surface.zig");

/// The edges `position` sticks to.
pub fn anchorsFor(position: schema.ClockPosition) layer_surface.Anchors {
    return switch (position) {
        .top_left => .{ .top = true, .left = true },
        .top => .{ .top = true },
        .top_right => .{ .top = true, .right = true },
        .left => .{ .left = true },
        .center => .{},
        .right => .{ .right = true },
        .bottom_left => .{ .bottom = true, .left = true },
        .bottom => .{ .bottom = true },
        .bottom_right => .{ .bottom = true, .right = true },
    };
}

/// The same `margin` on every edge (the config limits it far below `i32`); margins only count on anchored edges.
pub fn marginsFor(margin: u32) layer_surface.Margins {
    const pixels: i32 = @intCast(@min(margin, std.math.maxInt(i32)));
    return .{ .top = pixels, .bottom = pixels, .left = pixels, .right = pixels };
}

test "corners anchor two edges, sides one, the centre none" {
    const corner = anchorsFor(.bottom_right);
    try std.testing.expect(corner.bottom and corner.right and !corner.top and !corner.left);
    const side = anchorsFor(.top);
    try std.testing.expect(side.top and !side.left and !side.right and !side.bottom);
    try std.testing.expectEqual(layer_surface.Anchors{}, anchorsFor(.center));
}

test "the margin applies to every edge" {
    const margins = marginsFor(48);
    try std.testing.expectEqual(@as(i32, 48), margins.left);
    try std.testing.expectEqual(@as(i32, 48), margins.bottom);
}
