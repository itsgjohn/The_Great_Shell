// SPDX-License-Identifier: GPL-3.0-or-later
//! The requests one source leaves for another. A request is plain data: it
//! names what should happen, never who does it, so the sender needs no
//! pointer to the receiver. The request router delivers them (see
//! request_router.zig).

const power_actions = @import("../power/power_actions.zig");
const control_action = @import("../controls/control_action.zig");
const Demand = @import("../controls/reader_demand.zig").Demand;

/// One message between sources.
pub const Request = union(enum) {
    /// The output volume or mute changed; the OSD may show it.
    volume_changed,
    /// Mango's tags or windows changed; an open overview lists them again.
    windows_changed,
    /// Lock the screen, and maybe suspend once it is locked.
    lock: power_actions.LockRequest,
    /// Open the power menu.
    show_power_menu,
    /// Open the settings window.
    open_settings,
    /// Carry out what a control of the control centre asked for.
    control: control_action.Action,
    /// The control centre now needs these data readers open.
    controls_demand: Demand,
    /// The open control centre wants what the data readers know now.
    refresh_controls,
    /// Copy this text to the clipboard. The bytes belong to the sender and
    /// stay valid until the router has finished draining.
    copy_text: []const u8,
    /// A screenshot was saved; copy and announce it as the settings say.
    screenshot_saved,
};

test "a request is plain data that copies by value" {
    const std = @import("std");
    const original = Request{ .control = .{ .set_volume = 40 } };
    const copy = original;
    try std.testing.expectEqual(@as(u8, 40), copy.control.set_volume);
}
