// SPDX-License-Identifier: GPL-3.0-or-later
//! The `[desktop_clock]` section: an opt-in clock drawn on the desktop,
//! under the windows. Off by default; then no surface is made and no timer
//! runs for it.

const std = @import("std");
const common = @import("common.zig");

const Name = common.Name;

/// Limits of `size` (the height of the main glyphs, in pixels) and `margin`.
pub const min_clock_size = 24;
pub const max_clock_size = 400;
pub const max_clock_margin = 1000;

/// Most output names `outputs` can list.
pub const max_clock_outputs = 8;

/// What the clock looks like.
pub const ClockFace = enum { digital, column, analog, minimal };

/// Where the clock sits on its output.
pub const ClockPosition = enum {
    top_left,
    top,
    top_right,
    left,
    center,
    right,
    bottom_left,
    bottom,
    bottom_right,
};

/// The outputs that show the clock. An empty list means every output.
pub const OutputList = struct {
    items: [max_clock_outputs]Name = undefined,
    len: usize = 0,

    /// Adds a name at the end; fails when the list is full.
    pub fn append(self: *OutputList, name: Name) error{ListFull}!void {
        if (self.len == max_clock_outputs) return error.ListFull;
        self.items[self.len] = name;
        self.len += 1;
    }

    /// True when `name` is listed, or when the list is empty (all outputs).
    pub fn includes(self: *const OutputList, name: []const u8) bool {
        if (self.len == 0) return true;
        for (self.items[0..self.len]) |*item| {
            if (std.mem.eql(u8, item.slice(), name)) return true;
        }
        return false;
    }
};

/// The desktop clock.
pub const DesktopClock = struct {
    enabled: bool = false,
    face: ClockFace = .digital,
    position: ClockPosition = .center,
    /// Space between the clock and the screen edge it sits against.
    margin: u32 = 48,
    /// Height of the main glyphs in pixels.
    size: u32 = 96,
    /// Show the date line under the time.
    date: bool = true,
    /// Analog face only: draw a second hand (the clock then redraws every second).
    seconds: bool = false,
    format_12h: bool = false,
    outputs: OutputList = .{},
    /// A colour role of the palette.
    color: Name = Name.of("on_surface") catch unreachable,
};

test "the desktop clock is off by default, centred, on every output" {
    const clock = DesktopClock{};
    try std.testing.expect(!clock.enabled);
    try std.testing.expectEqual(ClockFace.digital, clock.face);
    try std.testing.expectEqual(ClockPosition.center, clock.position);
    try std.testing.expectEqual(@as(u32, 48), clock.margin);
    try std.testing.expectEqual(@as(u32, 96), clock.size);
    try std.testing.expect(clock.date and !clock.seconds and !clock.format_12h);
    try std.testing.expect(clock.outputs.includes("anything"));
    try std.testing.expectEqualStrings("on_surface", clock.color.slice());
}

test "a listed output list names only its outputs" {
    var list = OutputList{};
    try list.append(try Name.of("DP-1"));
    try std.testing.expect(list.includes("DP-1"));
    try std.testing.expect(!list.includes("HDMI-A-1"));
}
