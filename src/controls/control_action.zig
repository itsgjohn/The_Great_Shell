// SPDX-License-Identifier: GPL-3.0-or-later
//! What a control of the panel asks the shell to do. The panel only says
//! what was asked; the loop carries it out on the reader or setter that
//! owns the thing, so the sections stay free of I/O.

const music_state = @import("../music/music_state.zig");

/// One request from a control.
pub const Action = union(enum) {
    /// Switch the wifi radio.
    set_wifi: bool,
    /// Switch the bluetooth adapter.
    set_bluetooth: bool,
    /// Switch Do Not Disturb.
    set_dnd: bool,
    /// Switch the idle inhibit.
    set_idle_inhibit: bool,
    /// Set the output volume in percent.
    set_volume: u8,
    /// Flip the output's mute.
    toggle_mute,
    /// Set the backlight in percent.
    set_brightness: u8,
    /// Join the listed access point with this number.
    join_access_point: u8,
    /// Connect or disconnect the listed bluetooth device with this number.
    toggle_bluetooth_device: u8,
    /// Press a media button.
    music: music_state.Control,
    /// Use the history entry with this id: its default action, else drop it.
    pick_notification: u32,
    /// Empty the history.
    clear_notifications,
};
