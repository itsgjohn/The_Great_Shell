// SPDX-License-Identifier: GPL-3.0-or-later
//! Which popouts exist, which bar module opens each, and how the pointer's
//! place is described to the popout logic: over a trigger module on some
//! bar, over the open card, or elsewhere.

const std = @import("std");
const schema = @import("../config/schema.zig");

/// The popouts. A new popout adds its name here and its module in
/// `forModule`; the name is also the one in the log.
pub const Kind = enum {
    battery,
    audio,
    network,
    bluetooth,
    music,

    /// The popout `module` opens, or null when it has none.
    pub fn forModule(module: schema.BarModule) ?Kind {
        return switch (module) {
            .battery => .battery,
            .audio => .audio,
            .network => .network,
            .bluetooth => .bluetooth,
            .music => .music,
            else => null,
        };
    }

    /// The name used in log lines such as `popout: open battery`.
    pub fn name(self: Kind) []const u8 {
        return @tagName(self);
    }
};

/// A module that opens a popout, as found under the pointer.
pub const Trigger = struct {
    kind: Kind,
    /// Index of the bar in the bar set, which is also its output's index.
    bar_index: usize,
    /// Middle of the module in bar pixels, so the card can sit under it.
    centre_x: i32,

    /// True when both name the same module on the same bar. The centre is
    /// left out: it moves when the module's text changes width.
    pub fn same(self: Trigger, other: Trigger) bool {
        return self.kind == other.kind and self.bar_index == other.bar_index;
    }
};

/// What the pointer is over, as far as popouts care.
pub const Target = union(enum) {
    /// Not over a trigger or the card (another module, the desktop, ...).
    none,
    trigger: Trigger,
    card,

    /// True when both describe the same place.
    pub fn same(self: Target, other: Target) bool {
        return switch (self) {
            .none => other == .none,
            .card => other == .card,
            .trigger => |trigger| other == .trigger and trigger.same(other.trigger),
        };
    }
};

/// The horizontal stretch a trigger module took in the last paint.
pub const Span = struct {
    x: i32,
    width: u32,

    /// True when column `x` lies inside the span.
    pub fn contains(self: Span, x: f64) bool {
        const left: f64 = @floatFromInt(self.x);
        return x >= left and x < left + @as(f64, @floatFromInt(self.width));
    }

    /// The middle column of the span.
    pub fn centre(self: Span) i32 {
        return self.x + @as(i32, @intCast(self.width / 2));
    }
};

/// Where each popout's trigger was drawn on one bar; null when not drawn.
pub const Spans = std.EnumArray(Kind, ?Span);

test "only modules with a popout are triggers" {
    try std.testing.expectEqual(@as(?Kind, .battery), Kind.forModule(.battery));
    try std.testing.expectEqual(@as(?Kind, null), Kind.forModule(.clock));
    try std.testing.expectEqualStrings("battery", Kind.battery.name());
}

test "a trigger is the same wherever its centre moved" {
    const first = Trigger{ .kind = .battery, .bar_index = 0, .centre_x = 10 };
    const moved = Trigger{ .kind = .battery, .bar_index = 0, .centre_x = 30 };
    const other_bar = Trigger{ .kind = .battery, .bar_index = 1, .centre_x = 10 };
    try std.testing.expect(first.same(moved));
    try std.testing.expect(!first.same(other_bar));
    try std.testing.expect((Target{ .trigger = first }).same(.{ .trigger = moved }));
    try std.testing.expect(!(Target{ .trigger = first }).same(.card));
    try std.testing.expect((Target{ .none = {} }).same(.none));
}

test "a span holds its columns and knows its middle" {
    const span = Span{ .x = 100, .width = 40 };
    try std.testing.expect(span.contains(100));
    try std.testing.expect(span.contains(139.5));
    try std.testing.expect(!span.contains(140));
    try std.testing.expectEqual(@as(i32, 120), span.centre());
}
