// SPDX-License-Identifier: GPL-3.0-or-later
//! Sends each popout to its own file: how big its card is, how it draws and
//! what a click on it asks for. A new popout adds one line to each switch
//! and, when it shows new state, a field to `Data`.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;
const battery_state = @import("../battery/battery_state.zig");
const audio_state = @import("../audio/audio_state.zig");
const network_state = @import("../network/network_state.zig");
const wifi_state = @import("../network/wifi_state.zig");
const bluetooth_state = @import("../bluetooth/bluetooth_state.zig");
const music_state = @import("../music/music_state.zig");
const Cover = @import("../music/cover_art.zig").Cover;
const paint_kit = @import("widgets/paint_kit.zig");
const popout_input = @import("popout_input.zig");
const Kind = @import("popout_kind.zig").Kind;
const battery_popout = @import("battery_popout.zig");
const audio_popout = @import("audio_popout.zig");
const network_popout = @import("network_popout.zig");
const bluetooth_popout = @import("bluetooth_popout.zig");
const music_popout = @import("music_popout.zig");

/// Everything the popouts show, copied from the bar the card belongs to.
/// Compared as a whole to see whether the card must be drawn again.
pub const Data = struct {
    battery: battery_state.Reading = .{},
    audio: audio_state.Reading = .{},
    network: network_state.Reading = .{},
    wifi: wifi_state.Details = .{},
    bluetooth: bluetooth_state.Reading = .{},
    bluetooth_details: bluetooth_state.Details = .{},
    music: music_state.Reading = .{},
    music_cover: Cover = .{},
};

/// Size of a card in pixels.
pub const Size = struct { width: u32, height: u32 };

/// How big the card of `kind` is.
pub fn size(kind: Kind) Size {
    return switch (kind) {
        .battery => .{ .width = battery_popout.width, .height = battery_popout.height },
        .audio => .{ .width = audio_popout.width, .height = audio_popout.height },
        .network => .{ .width = network_popout.width, .height = network_popout.height },
        .bluetooth => .{ .width = bluetooth_popout.width, .height = bluetooth_popout.height },
        .music => .{ .width = music_popout.width, .height = music_popout.height },
    };
}

/// Draws the content of `kind` from `data` onto its card.
pub fn draw(kind: Kind, kit: paint_kit.Kit, canvas: Canvas, data: *const Data) !void {
    switch (kind) {
        .battery => try battery_popout.draw(kit, canvas, data.battery),
        .audio => try audio_popout.draw(kit, canvas, &data.audio),
        .network => try network_popout.draw(kit, canvas, data.network, &data.wifi),
        .bluetooth => try bluetooth_popout.draw(kit, canvas, data.bluetooth, &data.bluetooth_details),
        .music => try music_popout.draw(kit, canvas, &data.music, data.music_cover),
    }
}

/// What `input` at `x`, `y` on the card of `kind` asks for, if anything.
pub fn actionAt(kind: Kind, data: *const Data, input: popout_input.Input, x: f64, y: f64) ?popout_input.Action {
    return switch (kind) {
        .battery => battery_popout.actionAt(input, x, y),
        .audio => audio_popout.actionAt(input, &data.audio, x, y),
        .network => network_popout.actionAt(input, &data.wifi, x, y),
        .bluetooth => bluetooth_popout.actionAt(input, &data.bluetooth_details, x, y),
        .music => music_popout.actionAt(input, &data.music, x, y),
    };
}

/// The row or button under `x`, `y` on the card of `kind` that lights up
/// while hovered, or null; the number is the index its draw function asks
/// `Kit.hover` about.
pub fn hoverAt(kind: Kind, data: *const Data, x: f64, y: f64) ?u8 {
    return switch (kind) {
        .battery => null,
        .audio => audio_popout.hoverAt(&data.audio, x, y),
        .network => network_popout.hoverAt(&data.wifi, x, y),
        .bluetooth => bluetooth_popout.hoverAt(&data.bluetooth_details, x, y),
        .music => music_popout.hoverAt(&data.music, x, y),
    };
}

test "every popout has a card that fits on a small screen" {
    const smallest_output_width = 640;
    for (std.enums.values(Kind)) |kind| {
        const card = size(kind);
        try std.testing.expect(card.width > 0 and card.width < smallest_output_width);
        try std.testing.expect(card.height > 0);
    }
}
