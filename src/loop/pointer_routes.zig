// SPDX-License-Identifier: GPL-3.0-or-later
//! Hands what the pointer did on the bars and popout cards to the sources
//! that own what was hit: tags go to Mango, tray icons to the tray, popout
//! triggers and cards to the popouts (and their sliders and buttons to
//! audio, the system indicators and music), the control centre button to
//! the control centre, and input on an overlay to `overlay_routes.zig`.

const std = @import("std");
const Connection = @import("../wayland/connection.zig").Connection;
const OverlayRoutes = @import("overlay_routes.zig").OverlayRoutes;

/// Drains the pointer events the last dispatch queued and carries out what
/// each hit asked for. The popout card then matches where the pointer is.
pub fn handlePointer(connection: *Connection, routes: OverlayRoutes) void {
    const sources = routes.sources;
    const bars = routes.bars;
    while (connection.nextPointerEvent()) |event| {
        const result = bars.handlePointer(event);
        sources.popout.pointerOver(bars.popoutTarget());
        if (result.pressed_bar) sources.popout.closePopout();
        const action = result.action orelse continue;
        switch (action) {
            .switch_tag => |tag_number| sources.mango.switchTag(tag_number),
            .tray_item => |request| sources.tray.send(request.index, request.action),
            .popout_trigger => |trigger| sources.popout.pressTrigger(trigger),
            .toggle_controls => {
                _ = sources.controls.command(.toggle);
                sources.controls.show(bars);
            },
            .overlay => |input| routes.handlePointer(input),
            .popout => |card_action| switch (card_action) {
                .close => sources.popout.closePopout(),
                .set_volume => |percent| sources.audio.setVolume(percent),
                .toggle_mute => sources.audio.toggleMute(),
                .set_default_sink => |index| sources.audio.setDefaultSink(index),
                .set_wifi => |on| sources.system.setWifiEnabled(on),
                .join_access_point => |index| sources.system.activateAccessPoint(index),
                .set_bluetooth_power => |on| sources.system.setBluetoothPower(on),
                .toggle_bluetooth_device => |index| sources.system.toggleBluetoothDevice(index),
                .music => |control| sources.music.send(control),
            },
        }
    }
    sources.popout.show(bars);
}

test "every pointer action on the bars has a route" {
    // The switches above name each action, so this compiles only when
    // every action the bars report is routed.
    std.testing.refAllDecls(@This());
}
