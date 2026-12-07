// SPDX-License-Identifier: GPL-3.0-or-later
//! What the readers know that the control centre's sections show: plain
//! copies of the audio, brightness, network, bluetooth, media and
//! notification state, gathered by the loop each turn while the panel is
//! open. The sections draw from this and never reach into a reader.

const std = @import("std");
const audio_state = @import("../audio/audio_state.zig");
const network_state = @import("../network/network_state.zig");
const wifi_state = @import("../network/wifi_state.zig");
const bluetooth_state = @import("../bluetooth/bluetooth_state.zig");
const music_state = @import("../music/music_state.zig");
const BoundedText = @import("../notifications/bounded_text.zig").BoundedText;
const notification = @import("../notifications/notification.zig");

/// How many of the newest history entries the panel lists.
pub const history_rows = 4;
/// Longest summary kept for a history row; the row cuts it to its width.
pub const row_summary_capacity = 96;

/// One notification of the history, as the panel lists it.
pub const HistoryRow = struct {
    id: u32 = 0,
    app: notification.AppNameText = .{},
    summary: BoundedText(row_summary_capacity) = .{},
    received_unix_s: i64 = 0,
};

/// The notification history and Do Not Disturb.
pub const Notifications = struct {
    /// False while `[notifications] enabled` is off: there is no history.
    enabled: bool = false,
    dnd: bool = false,
    /// How many notifications the history holds, listed or not.
    total: u16 = 0,
    count: u8 = 0,
    rows: [history_rows]HistoryRow = @splat(.{}),

    /// The rows to list, newest first.
    pub fn list(self: *const Notifications) []const HistoryRow {
        return self.rows[0..self.count];
    }
};

/// Everything the sections show. Compared as a whole to see whether the
/// panel must be drawn again.
pub const Data = struct {
    audio: audio_state.Reading = .{},
    /// The backlight level; null when there is no backlight.
    brightness: ?u8 = null,
    network: network_state.Reading = .{},
    wifi: wifi_state.Details = .{},
    bluetooth: bluetooth_state.Reading = .{},
    bluetooth_details: bluetooth_state.Details = .{},
    music: music_state.Reading = .{},
    notifications: Notifications = .{},
    /// The compositor can inhibit idling; the toggle is hidden otherwise.
    idle_inhibit_available: bool = false,
    idle_inhibit_on: bool = false,
};

test "the rows listed are the ones filled" {
    var notifications = Notifications{};
    try std.testing.expectEqual(@as(usize, 0), notifications.list().len);
    notifications.count = 2;
    try std.testing.expectEqual(@as(usize, 2), notifications.list().len);
}
