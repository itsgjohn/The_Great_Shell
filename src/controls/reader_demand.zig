// SPDX-License-Identifier: GPL-3.0-or-later
//! Which data readers an open control centre needs, from the sections and
//! toggles the config lists. The readers themselves stay with their loop
//! sources (system bus, PipeWire, MPRIS, backlight); a source opens a reader
//! when the bar shows its module or this demand asks for it, so the panel
//! shares a reader with the bar and never opens a second one. A closed panel
//! demands nothing.

const std = @import("std");
const schema = @import("../config/schema.zig");

/// The readers the panel wants open.
pub const Demand = struct {
    /// NetworkManager's connection state (system bus).
    network: bool = false,
    /// The wifi radio and access points (system bus).
    wifi: bool = false,
    /// BlueZ adapter and devices (system bus).
    bluetooth: bool = false,
    /// The default sink's volume (PipeWire).
    audio: bool = false,
    /// The backlight level.
    brightness: bool = false,
    /// MPRIS players (session bus).
    music: bool = false,

    /// What an open panel with `controls` settings needs.
    pub fn forOpenPanel(controls: *const schema.Controls) Demand {
        var demand = Demand{};
        for (controls.sections.slice()) |section| demand.addSection(section, &controls.toggles);
        return demand;
    }

    fn addSection(self: *Demand, section: schema.ControlsSection, toggles: *const schema.ToggleList) void {
        switch (section) {
            .header, .notifications => {},
            .toggles => {
                if (toggles.contains(.wifi)) {
                    self.network = true;
                    self.wifi = true;
                }
                if (toggles.contains(.bluetooth)) self.bluetooth = true;
            },
            .levels => {
                self.audio = true;
                self.brightness = true;
            },
            .connections => {
                self.network = true;
                self.wifi = true;
                self.bluetooth = true;
            },
            .media => self.music = true,
        }
    }

    /// True when a reader on the system bus is wanted.
    pub fn needsSystemBus(self: Demand) bool {
        return self.network or self.wifi or self.bluetooth;
    }
};

const testing = std.testing;

test "a closed panel or one with only header and notifications wants nothing" {
    try testing.expectEqual(Demand{}, Demand{});
    var controls = schema.Controls{};
    controls.sections = schema.SectionList.of(&.{ .header, .notifications });
    try testing.expectEqual(Demand{}, Demand.forOpenPanel(&controls));
}

test "levels alone want PipeWire and the backlight but no system bus" {
    var controls = schema.Controls{};
    controls.sections = schema.SectionList.of(&.{.levels});
    const demand = Demand.forOpenPanel(&controls);
    try testing.expect(demand.audio and demand.brightness);
    try testing.expect(!demand.needsSystemBus() and !demand.music);
}

test "toggles want only the readers of the toggles listed" {
    var controls = schema.Controls{};
    controls.sections = schema.SectionList.of(&.{.toggles});
    controls.toggles = schema.ToggleList.of(&.{ .dnd, .bluetooth });
    const demand = Demand.forOpenPanel(&controls);
    try testing.expect(demand.bluetooth and !demand.wifi and !demand.network);
}

test "the default sections want every reader" {
    const demand = Demand.forOpenPanel(&schema.Controls{});
    try testing.expect(demand.network and demand.wifi and demand.bluetooth);
    try testing.expect(demand.audio and demand.brightness and demand.music);
}
