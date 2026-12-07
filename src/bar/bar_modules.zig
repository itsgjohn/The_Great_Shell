// SPDX-License-Identifier: GPL-3.0-or-later
//! The values sources hand to the bars, one tagged union case per kind of
//! value. `BarSet.update` takes one and every bar passes it to its modules,
//! which decide whether they need a redraw. A `switch` over the union picks
//! the module, so a missing case is a compile error.

const std = @import("std");
const BarModule = @import("../config/schema.zig").BarModule;
const MangoState = @import("../mango/mango_state.zig").MangoState;
const TrayEntry = @import("../tray/tray_icons.zig").Entry;
const battery_state = @import("../battery/battery_state.zig");
const network_state = @import("../network/network_state.zig");
const bluetooth_state = @import("../bluetooth/bluetooth_state.zig");
const audio_state = @import("../audio/audio_state.zig");
const music_state = @import("../music/music_state.zig");

/// A new value for one or more bar modules.
pub const Change = union(enum) {
    /// The clock text, e.g. "12:34".
    clock: []const u8,
    /// The Mango state (null without Mango); each bar takes the tags and
    /// title of its own monitor from it.
    mango: ?*const MangoState,
    /// The tray icons, borrowed until the next change.
    tray: []const TrayEntry,
    battery: battery_state.Reading,
    network: network_state.Reading,
    bluetooth: bluetooth_state.Reading,
    audio: audio_state.Reading,
    music: music_state.Reading,

    /// The bar modules the value is for; a bar showing none of them ignores it.
    pub fn modules(self: Change) []const BarModule {
        return switch (self) {
            .clock => &.{.clock},
            .mango => &.{ .tags, .title },
            .tray => &.{.tray},
            .battery => &.{.battery},
            .network => &.{.network},
            .bluetooth => &.{.bluetooth},
            .audio => &.{.audio},
            .music => &.{.music},
        };
    }
};

test "a change names the modules it is for" {
    const change: Change = .{ .clock = "12:34" };
    try std.testing.expectEqualSlices(BarModule, &.{.clock}, change.modules());
    const mango: Change = .{ .mango = null };
    try std.testing.expectEqualSlices(BarModule, &.{ .tags, .title }, mango.modules());
}
