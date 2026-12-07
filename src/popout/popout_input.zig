// SPDX-License-Identifier: GPL-3.0-or-later
//! The pointer inputs a popout card reacts to, and the actions they can ask
//! the shell for. A popout with controls adds its actions here (for example
//! `set_volume`) and the event loop carries them out.

const std = @import("std");
const Control = @import("../music/music_state.zig").Control;

/// What the pointer did on the card.
pub const Input = union(enum) {
    /// The left button went down.
    press,
    /// The pointer moved while the left button is held.
    drag,
    /// A scroll by this much (positive is down or right).
    scroll: f64,
};

/// What a card input asks for.
pub const Action = union(enum) {
    /// Close the popout (its close spot was clicked).
    close,
    /// Set the default output's volume to this percent (audio).
    set_volume: u8,
    /// Mute or unmute the default output (audio).
    toggle_mute,
    /// Make the listed output device with this index the default (audio).
    set_default_sink: u8,
    /// Turn the wifi radio on (true) or off (network).
    set_wifi: bool,
    /// Join the listed access point with this index (network).
    join_access_point: u8,
    /// Turn the bluetooth adapter on (true) or off.
    set_bluetooth_power: bool,
    /// Connect or disconnect the listed device with this index (bluetooth).
    toggle_bluetooth_device: u8,
    /// Send this button to the media player (music).
    music: Control,
};

test {
    std.testing.refAllDecls(@This());
}
