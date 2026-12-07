// SPDX-License-Identifier: GPL-3.0-or-later
//! What the pointer did on an overlay surface, in the one shape every
//! overlay's `pointerInput` takes: where it is and what it did there. The
//! pointer router turns Wayland pointer events into this; each overlay turns
//! it into its own feature's input.

const std = @import("std");
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const Axis = @import("../wayland/pointer.zig").PointerEvent.Axis;

/// Linux input codes of the mouse buttons (`BTN_LEFT`, `BTN_RIGHT`,
/// `BTN_MIDDLE`).
pub const left_button = 0x110;
pub const right_button = 0x111;
pub const middle_button = 0x112;

/// Where the pointer is: the surface under it and the position on it.
pub const PointerAt = struct {
    surface: SurfaceId,
    x: f64,
    y: f64,
};

/// What the pointer did at that place.
pub const Gesture = union(enum) {
    /// The pointer came over the surface or moved on it.
    hover,
    /// A button went down; the Linux button code.
    press: u32,
    /// A button came up; the Linux button code.
    release: u32,
    /// The wheel or touchpad scrolled.
    scroll: Axis,
    /// The pointer left the surface.
    leave,
};

/// The input of the panels that only follow hovering and left clicks
/// (`Input` is a union with `hover` and `press`, both of `hit`'s type).
/// Null for every other gesture, which those panels ignore.
pub fn hoverOrPress(comptime Input: type, hit: anytype, gesture: Gesture) ?Input {
    return switch (gesture) {
        .hover => .{ .hover = hit },
        .press => |code| if (code == left_button) .{ .press = hit } else null,
        .release, .scroll, .leave => null,
    };
}

test "hover and left press reach the panel; other gestures do not" {
    const Input = union(enum) { hover: u8, press: u8 };
    try std.testing.expectEqual(Input{ .hover = 3 }, hoverOrPress(Input, @as(u8, 3), .hover).?);
    try std.testing.expectEqual(Input{ .press = 4 }, hoverOrPress(Input, @as(u8, 4), .{ .press = left_button }).?);
    try std.testing.expect(hoverOrPress(Input, @as(u8, 4), .{ .press = right_button }) == null);
    try std.testing.expect(hoverOrPress(Input, @as(u8, 4), .{ .release = left_button }) == null);
    try std.testing.expect(hoverOrPress(Input, @as(u8, 4), .leave) == null);
}
