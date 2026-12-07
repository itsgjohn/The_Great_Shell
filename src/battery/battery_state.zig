// SPDX-License-Identifier: GPL-3.0-or-later
//! What the bar knows about the battery: whether there is one, its charge
//! and what it is doing, and which icon and text show that. No D-Bus here,
//! so it can be tested alone.

const std = @import("std");

/// At or below this charge the icon warns, unless the battery is charging.
pub const low_percent: u8 = 10;
/// The most the percent can be.
pub const full_percent: u8 = 100;
/// Longest text `percentText` writes ("100%").
pub const text_capacity = 4;
/// Room for the longest text `durationText` writes, such as "99999 h 59 min".
pub const duration_capacity = 32;

const seconds_per_minute = 60;
const minutes_per_hour = 60;

/// What the battery is doing, as UPower's `State` numbers them.
pub const State = enum(u32) {
    unknown = 0,
    charging = 1,
    discharging = 2,
    empty = 3,
    fully_charged = 4,
    pending_charge = 5,
    pending_discharge = 6,
    _,

    /// A short word for the log, such as `discharging`.
    pub fn label(self: State) []const u8 {
        return switch (self) {
            .charging => "charging",
            .discharging => "discharging",
            .empty => "empty",
            .fully_charged => "full",
            .pending_charge => "pending-charge",
            .pending_discharge => "pending-discharge",
            else => "unknown",
        };
    }

    /// The state as a person reads it, for the popout.
    pub fn title(self: State) []const u8 {
        return switch (self) {
            .charging => "Charging",
            .discharging => "Discharging",
            .empty => "Empty",
            .fully_charged => "Fully charged",
            .pending_charge, .pending_discharge => "Not charging",
            else => "Unknown",
        };
    }

    /// True while power flows into the battery.
    pub fn isCharging(self: State) bool {
        return self == .charging or self == .pending_charge;
    }
};

/// One look at the battery. Compared as a whole to see whether it changed.
pub const Reading = struct {
    /// False on machines without a battery; the module then takes no room.
    present: bool = false,
    percent: u8 = 0,
    state: State = .unknown,
    /// UPower's estimates in seconds; 0 when it has none.
    time_to_empty_seconds: i64 = 0,
    time_to_full_seconds: i64 = 0,

    /// What the popout says about the time left: which estimate, and how
    /// many seconds.
    pub const Remaining = struct { label: []const u8, seconds: i64 };

    /// Turns UPower's `Percentage` (0 to 100, fractional) into a whole
    /// percent, rounded and kept in range.
    pub fn percentFrom(value: f64) u8 {
        if (!(value > 0)) return 0;
        if (value >= full_percent) return full_percent;
        return @intFromFloat(@round(value));
    }

    /// True when the charge is low and not being topped up.
    pub fn isLow(self: Reading) bool {
        return self.percent <= low_percent and !self.state.isCharging();
    }

    /// The Material Icons name that shows this reading.
    pub fn iconName(self: Reading) []const u8 {
        if (self.state.isCharging()) return "battery_charging_full";
        if (self.state == .fully_charged) return "battery_full";
        if (self.isLow()) return "battery_alert";
        const level = @as(usize, self.percent) * level_icons.len / (full_percent + 1);
        return level_icons[level];
    }

    /// Writes the charge as text such as `87%` into `buffer`.
    pub fn percentText(self: Reading, buffer: *[text_capacity]u8) []const u8 {
        return std.fmt.bufPrint(buffer, "{d}%", .{self.percent}) catch unreachable;
    }

    /// True when the bar shows `other` the same way: the estimates, which
    /// UPower changes often, are left out, so they neither log nor redraw
    /// the bar.
    pub fn looksLike(self: Reading, other: Reading) bool {
        return self.present == other.present and self.percent == other.percent and self.state == other.state;
    }

    /// The estimate that fits the state, or null when UPower has none.
    pub fn remaining(self: Reading) ?Remaining {
        if (self.state.isCharging() and self.time_to_full_seconds > 0) {
            return .{ .label = "Time to full", .seconds = self.time_to_full_seconds };
        }
        if (self.state == .discharging and self.time_to_empty_seconds > 0) {
            return .{ .label = "Time to empty", .seconds = self.time_to_empty_seconds };
        }
        return null;
    }
};

/// Writes `seconds` as text such as `2 h 05 min` or `45 min` into `buffer`.
pub fn durationText(seconds: i64, buffer: *[duration_capacity]u8) []const u8 {
    const minutes = @divTrunc(@max(seconds, 0), seconds_per_minute);
    if (minutes == 0) return "under 1 min";
    const hours = @divTrunc(minutes, minutes_per_hour);
    const rest = @rem(minutes, minutes_per_hour);
    if (hours == 0) return std.fmt.bufPrint(buffer, "{d} min", .{rest}) catch unreachable;
    // An absurd estimate would not fit; it is shown as the longest one that does.
    return std.fmt.bufPrint(buffer, "{d} h {d:0>2} min", .{ hours, rest }) catch "a long time";
}

// From empty to full; a charge is spread evenly over them.
const level_icons = [_][]const u8{
    "battery_0_bar", "battery_1_bar", "battery_2_bar", "battery_3_bar",
    "battery_4_bar", "battery_5_bar", "battery_6_bar", "battery_full",
};

test "a percentage is rounded and kept in range" {
    try std.testing.expectEqual(@as(u8, 0), Reading.percentFrom(-3));
    try std.testing.expectEqual(@as(u8, 0), Reading.percentFrom(std.math.nan(f64)));
    try std.testing.expectEqual(@as(u8, 88), Reading.percentFrom(87.5));
    try std.testing.expectEqual(@as(u8, 100), Reading.percentFrom(250));
}

test "the icon follows charging, warning and level" {
    const charging = Reading{ .present = true, .percent = 5, .state = .charging };
    try std.testing.expectEqualStrings("battery_charging_full", charging.iconName());
    const full = Reading{ .present = true, .percent = 100, .state = .fully_charged };
    try std.testing.expectEqualStrings("battery_full", full.iconName());
    const low = Reading{ .present = true, .percent = low_percent, .state = .discharging };
    try std.testing.expectEqualStrings("battery_alert", low.iconName());
    const half = Reading{ .present = true, .percent = 50, .state = .discharging };
    try std.testing.expectEqualStrings("battery_3_bar", half.iconName());
    const nearly = Reading{ .present = true, .percent = 99, .state = .discharging };
    try std.testing.expectEqualStrings("battery_full", nearly.iconName());
}

test "an unknown state number reads as unknown" {
    const state: State = @fromBackingInt(@intCast(42));
    try std.testing.expectEqualStrings("unknown", state.label());
    try std.testing.expect(!state.isCharging());
}

test "the time left follows the state" {
    const charging = Reading{ .present = true, .state = .charging, .time_to_full_seconds = 600, .time_to_empty_seconds = 9 };
    try std.testing.expectEqualStrings("Time to full", charging.remaining().?.label);
    const discharging = Reading{ .present = true, .state = .discharging, .time_to_empty_seconds = 7500 };
    try std.testing.expectEqual(@as(i64, 7500), discharging.remaining().?.seconds);
    const full = Reading{ .present = true, .state = .fully_charged, .time_to_empty_seconds = 7500 };
    try std.testing.expect(full.remaining() == null);
}

test "durations are written in hours and minutes" {
    var buffer: [duration_capacity]u8 = undefined;
    try std.testing.expectEqualStrings("2 h 05 min", durationText(7500, &buffer));
    try std.testing.expectEqualStrings("45 min", durationText(2700, &buffer));
    try std.testing.expectEqualStrings("under 1 min", durationText(30, &buffer));
}

test "estimates alone do not change how the bar looks" {
    const before = Reading{ .present = true, .percent = 50, .time_to_empty_seconds = 100 };
    const after = Reading{ .present = true, .percent = 50, .time_to_empty_seconds = 90 };
    try std.testing.expect(before.looksLike(after));
    try std.testing.expect(!before.looksLike(.{ .present = true, .percent = 49 }));
}

test "the percent text has room for 100%" {
    var buffer: [text_capacity]u8 = undefined;
    const full = Reading{ .present = true, .percent = 100 };
    try std.testing.expectEqualStrings("100%", full.percentText(&buffer));
}
