// SPDX-License-Identifier: GPL-3.0-or-later
//! What a click or scroll on a tray icon asks the item to do, and the
//! StatusNotifierItem method call that carries it out.

const std = @import("std");
const Message = @import("../dbus/message.zig").Message;

/// Scroll units the compositor reports for one wheel notch (libinput's 15
/// degrees). A smaller touchpad move still counts as one step.
pub const axis_units_per_step = 15.0;

/// Which way a scroll went, as the `Scroll` method spells it.
pub const Orientation = enum {
    vertical,
    horizontal,

    /// The text the item expects.
    pub fn text(self: Orientation) [:0]const u8 {
        return switch (self) {
            .vertical => "vertical",
            .horizontal => "horizontal",
        };
    }
};

/// One request to an item.
pub const Action = union(enum) {
    /// Left click.
    activate,
    /// Middle click.
    secondary_activate,
    /// Right click.
    context_menu,
    /// Wheel; `delta` is in notches, positive meaning up or left (Qt's
    /// convention, which most items follow).
    scroll: Scroll,

    pub const Scroll = struct { delta: i32, orientation: Orientation };

    /// The StatusNotifierItem method that carries out this action.
    pub fn member(self: Action) [:0]const u8 {
        return switch (self) {
            .activate => "Activate",
            .secondary_activate => "SecondaryActivate",
            .context_menu => "ContextMenu",
            .scroll => "Scroll",
        };
    }

    /// Appends the method's arguments. The bar does not know where it sits
    /// on the screen, so click positions are sent as 0, 0, which the spec
    /// allows.
    pub fn appendArguments(self: Action, call: Message) !void {
        switch (self) {
            .scroll => |scroll| {
                try call.appendInt32(scroll.delta);
                try call.appendString(scroll.orientation.text());
            },
            else => {
                try call.appendInt32(0);
                try call.appendInt32(0);
            },
        }
    }
};

/// Turns a Wayland axis value (positive = down or right) into notches in
/// the item's convention (positive = up or left). Never returns 0, so even a
/// small move scrolls once.
pub fn scrollSteps(axis_value: f64) i32 {
    const steps: i32 = @intFromFloat(@round(axis_value / axis_units_per_step));
    if (steps != 0) return -steps;
    return if (axis_value > 0) -1 else 1;
}

test "a wheel notch is one step, reversed" {
    try std.testing.expectEqual(@as(i32, -1), scrollSteps(15));
    try std.testing.expectEqual(@as(i32, 2), scrollSteps(-30));
}

test "a tiny scroll still moves one step" {
    try std.testing.expectEqual(@as(i32, -1), scrollSteps(0.5));
    try std.testing.expectEqual(@as(i32, 1), scrollSteps(-0.5));
}

test "each action names its method" {
    try std.testing.expectEqualStrings("Activate", (Action{ .activate = {} }).member());
    try std.testing.expectEqualStrings("ContextMenu", (Action{ .context_menu = {} }).member());
    const scroll: Action = .{ .scroll = .{ .delta = 1, .orientation = .horizontal } };
    try std.testing.expectEqualStrings("Scroll", scroll.member());
    try std.testing.expectEqualStrings("horizontal", scroll.scroll.orientation.text());
}
