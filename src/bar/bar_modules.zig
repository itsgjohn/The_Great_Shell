// SPDX-License-Identifier: GPL-3.0-or-later
//! The values sources hand to the bars, one tagged union case per bar
//! module. `BarSet.update` takes one and every bar passes it to its module,
//! which decides whether it needs a redraw. A `switch` over the union picks
//! the module, so a missing case is a compile error.

const std = @import("std");
const BarModule = @import("../config/schema.zig").BarModule;

/// A new value for one bar module.
pub const Change = union(enum) {
    /// The clock text, e.g. "12:34".
    clock: []const u8,

    /// The bar module the value is for.
    pub fn module(self: Change) BarModule {
        return switch (self) {
            .clock => .clock,
        };
    }
};

test "a change names the module it is for" {
    const change: Change = .{ .clock = "12:34" };
    try std.testing.expectEqual(BarModule.clock, change.module());
}
