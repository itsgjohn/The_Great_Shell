// SPDX-License-Identifier: GPL-3.0-or-later
//! What the network popout knows about wifi: whether it is on and the access
//! points in range, best first. No D-Bus here, so it can be tested alone.

const std = @import("std");
const PathBuffer = @import("path_buffer.zig").PathBuffer;
const network_state = @import("network_state.zig");

/// The longest SSID there is, in bytes.
pub const ssid_capacity = 32;
/// How many access points the card lists.
pub const listed_count = 5;
/// How many access points are looked at before the best are picked.
pub const candidate_capacity = 32;

/// One access point as the card shows it. Plain data, so a whole list can be
/// compared to see whether the card must be drawn again.
pub const AccessPoint = struct {
    ssid_bytes: [ssid_capacity]u8 = @splat(0),
    ssid_len: u8 = 0,
    /// Signal strength in percent.
    strength: u8 = 0,
    /// Needs a password.
    secured: bool = false,
    /// The one the machine is connected to.
    active: bool = false,
    /// A saved connection for it exists, so a click can join it.
    saved: bool = false,

    /// Stores `ssid`, cut to `ssid_capacity` bytes.
    pub fn setSsid(self: *AccessPoint, name: []const u8) void {
        const len = @min(name.len, ssid_capacity);
        @memcpy(self.ssid_bytes[0..len], name[0..len]);
        self.ssid_len = @intCast(len);
    }

    /// The network's name.
    pub fn ssid(self: *const AccessPoint) []const u8 {
        return self.ssid_bytes[0..self.ssid_len];
    }

    /// The Material Icons name for the signal strength.
    pub fn iconName(self: AccessPoint) []const u8 {
        return (network_state.Reading{ .kind = .wifi, .strength = self.strength }).iconName();
    }
};

/// The wifi state the popout draws.
pub const Details = struct {
    /// True when the machine has a wifi device.
    available: bool = false,
    /// The radio is on (NetworkManager's `WirelessEnabled`).
    enabled: bool = false,
    count: u8 = 0,
    access_points: [listed_count]AccessPoint = @splat(.{}),

    /// The access points to list, best first.
    pub fn list(self: *const Details) []const AccessPoint {
        return self.access_points[0..self.count];
    }
};

/// An access point with the bus objects a click needs.
pub const Candidate = struct {
    access_point: AccessPoint = .{},
    /// The access point's object path.
    path: PathBuffer = .{},
    /// The saved connection that joins it; empty when none is saved.
    connection: PathBuffer = .{},
};

/// Moves the best access points of `candidates` (which is reordered) into
/// `chosen` and returns how many. The connected one comes first, then the
/// strongest. Hidden networks (no SSID) are skipped, and so are further
/// access points of a network already chosen (a router with several radios).
pub fn choose(candidates: []Candidate, chosen: *[listed_count]Candidate) usize {
    std.mem.sort(Candidate, candidates, {}, comesBefore);
    var count: usize = 0;
    for (candidates) |candidate| {
        if (count == listed_count) break;
        if (candidate.access_point.ssid_len == 0) continue;
        if (alreadyChosen(chosen[0..count], candidate.access_point.ssid())) continue;
        chosen[count] = candidate;
        count += 1;
    }
    return count;
}

fn comesBefore(_: void, first: Candidate, second: Candidate) bool {
    if (first.access_point.active != second.access_point.active) return first.access_point.active;
    return first.access_point.strength > second.access_point.strength;
}

fn alreadyChosen(chosen: []const Candidate, ssid: []const u8) bool {
    for (chosen) |candidate| {
        if (std.mem.eql(u8, candidate.access_point.ssid(), ssid)) return true;
    }
    return false;
}

fn testCandidate(ssid: []const u8, strength: u8, active: bool) Candidate {
    var candidate = Candidate{};
    candidate.access_point.setSsid(ssid);
    candidate.access_point.strength = strength;
    candidate.access_point.active = active;
    return candidate;
}

test "the connected network comes first, then the strongest" {
    var candidates = [_]Candidate{
        testCandidate("weak", 20, false),
        testCandidate("strong", 90, false),
        testCandidate("home", 40, true),
    };
    var chosen: [listed_count]Candidate = @splat(.{});
    try std.testing.expectEqual(@as(usize, 3), choose(&candidates, &chosen));
    try std.testing.expectEqualStrings("home", chosen[0].access_point.ssid());
    try std.testing.expectEqualStrings("strong", chosen[1].access_point.ssid());
    try std.testing.expectEqualStrings("weak", chosen[2].access_point.ssid());
}

test "hidden networks and repeated names are skipped" {
    var candidates = [_]Candidate{
        testCandidate("", 99, false),
        testCandidate("mesh", 60, false),
        testCandidate("mesh", 80, false),
    };
    var chosen: [listed_count]Candidate = @splat(.{});
    try std.testing.expectEqual(@as(usize, 1), choose(&candidates, &chosen));
    try std.testing.expectEqual(@as(u8, 80), chosen[0].access_point.strength);
}

test "only the best few are listed" {
    var candidates: [listed_count + 3]Candidate = undefined;
    for (&candidates, 0..) |*candidate, index| {
        var name: [4]u8 = undefined;
        const text = std.fmt.bufPrint(&name, "n{d}", .{index}) catch unreachable;
        candidate.* = testCandidate(text, @intCast(10 + index), false);
    }
    var chosen: [listed_count]Candidate = @splat(.{});
    try std.testing.expectEqual(@as(usize, listed_count), choose(&candidates, &chosen));
    try std.testing.expectEqual(@as(u8, 10 + listed_count + 2), chosen[0].access_point.strength);
}

test "a long SSID is cut and the icon follows the strength" {
    var access_point = AccessPoint{ .strength = 90 };
    access_point.setSsid("a name that is far longer than thirty-two bytes");
    try std.testing.expectEqual(@as(usize, ssid_capacity), access_point.ssid().len);
    try std.testing.expectEqualStrings("wifi", access_point.iconName());
}
