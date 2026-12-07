// SPDX-License-Identifier: GPL-3.0-or-later
//! The MPRIS players on the session bus and which one the shell follows: a
//! playing one, else the one active most recently. No bus code here, so the
//! choice can be tested on its own.

const std = @import("std");
const FixedText = @import("fixed_text.zig").FixedText;
const music_state = @import("music_state.zig");

/// Players followed at once; more are ignored (and logged by the reader).
pub const capacity = 16;
/// Longest D-Bus name, as the D-Bus specification limits it.
pub const name_capacity = 255;

pub const BusName = FixedText(name_capacity);

/// One player.
pub const Player = struct {
    /// The connection's unique name (":1.42"); signals and replies carry it.
    unique_name: BusName,
    /// Its `org.mpris.MediaPlayer2.*` name.
    bus_name: BusName,
    /// Larger is more recent: set when it appears or reports a change.
    last_active: u64 = 0,
    /// False until its properties were first read; until then it is not
    /// chosen, so the bar never shows an empty track in between.
    ready: bool = false,
    reading: music_state.Reading = .{ .available = true },
};

/// Every player, in no particular order.
pub const PlayerList = struct {
    players: [capacity]Player = undefined,
    count: usize = 0,
    /// The stamp the next activity gets.
    next_stamp: u64 = 1,

    /// Adds a player; false when the list is full or a name is too long. A
    /// player already listed is kept as it is.
    pub fn add(self: *PlayerList, unique_name: []const u8, bus_name: []const u8) bool {
        if (self.contains(unique_name, bus_name)) return true;
        if (self.count == capacity) return false;
        if (unique_name.len > name_capacity or bus_name.len > name_capacity) return false;
        self.players[self.count] = .{ .unique_name = BusName.of(unique_name), .bus_name = BusName.of(bus_name) };
        self.markActive(&self.players[self.count]);
        self.count += 1;
        return true;
    }

    /// Removes the player `unique_name` registered as `bus_name`, if listed.
    pub fn remove(self: *PlayerList, unique_name: []const u8, bus_name: []const u8) void {
        const index = self.indexOf(unique_name, bus_name) orelse return;
        // Order does not matter, so the last one fills the gap.
        self.count -= 1;
        self.players[index] = self.players[self.count];
    }

    fn contains(self: *const PlayerList, unique_name: []const u8, bus_name: []const u8) bool {
        return self.indexOf(unique_name, bus_name) != null;
    }

    fn indexOf(self: *const PlayerList, unique_name: []const u8, bus_name: []const u8) ?usize {
        for (self.players[0..self.count], 0..) |*player, index| {
            if (!std.mem.eql(u8, player.unique_name.slice(), unique_name)) continue;
            if (std.mem.eql(u8, player.bus_name.slice(), bus_name)) return index;
        }
        return null;
    }

    /// The player whose connection is `unique_name`, or null.
    pub fn find(self: *PlayerList, unique_name: []const u8) ?*Player {
        for (self.players[0..self.count]) |*player| {
            if (std.mem.eql(u8, player.unique_name.slice(), unique_name)) return player;
        }
        return null;
    }

    /// Makes `player` the most recently active.
    pub fn markActive(self: *PlayerList, player: *Player) void {
        player.last_active = self.next_stamp;
        self.next_stamp += 1;
    }

    /// The player to show: the most recent playing one, else the most
    /// recent one; null when no player is ready.
    pub fn chosen(self: *const PlayerList) ?*const Player {
        var best: ?*const Player = null;
        for (self.players[0..self.count]) |*player| {
            if (!player.ready) continue;
            if (best == null or comesFirst(player, best.?)) best = player;
        }
        return best;
    }

    fn comesFirst(player: *const Player, other: *const Player) bool {
        const playing = player.reading.status == .playing;
        const other_playing = other.reading.status == .playing;
        if (playing != other_playing) return playing;
        return player.last_active > other.last_active;
    }

    /// What the bar shows: the chosen player's reading, or none.
    pub fn reading(self: *const PlayerList) music_state.Reading {
        const player = self.chosen() orelse return .{};
        return player.reading;
    }
};

const testing = std.testing;
const prefix = "org.mpris.MediaPlayer2.";

test "an empty list shows no player" {
    const list = PlayerList{};
    try testing.expect(list.chosen() == null);
    try testing.expect(!list.reading().available);
}

test "a playing player wins over a more recent paused one" {
    var list = PlayerList{};
    try testing.expect(list.add(":1.1", prefix ++ "one"));
    try testing.expect(list.add(":1.2", prefix ++ "two"));
    try testing.expect(list.chosen() == null);
    list.find(":1.1").?.ready = true;
    list.find(":1.2").?.ready = true;
    try testing.expectEqualStrings(prefix ++ "two", list.chosen().?.bus_name.slice());

    list.find(":1.1").?.reading.status = .playing;
    try testing.expectEqualStrings(prefix ++ "one", list.chosen().?.bus_name.slice());

    list.find(":1.2").?.reading.status = .playing;
    list.markActive(list.find(":1.2").?);
    try testing.expectEqualStrings(prefix ++ "two", list.chosen().?.bus_name.slice());
}

test "a removed player is forgotten" {
    var list = PlayerList{};
    try testing.expect(list.add(":1.1", prefix ++ "one"));
    try testing.expect(list.add(":1.2", prefix ++ "two"));
    list.remove(":1.1", prefix ++ "other");
    try testing.expectEqual(@as(usize, 2), list.count);
    list.remove(":1.1", prefix ++ "one");
    try testing.expectEqual(@as(usize, 1), list.count);
    try testing.expect(list.find(":1.1") == null);
    try testing.expect(list.find(":1.2") != null);
}

test "the list refuses players past its capacity" {
    var list = PlayerList{};
    var name_buffer: [8]u8 = undefined;
    for (0..capacity) |index| {
        const unique_name = try std.fmt.bufPrint(&name_buffer, ":1.{d}", .{index});
        try testing.expect(list.add(unique_name, prefix ++ "one"));
    }
    try testing.expect(!list.add(":2.0", prefix ++ "two"));
}

test "adding a listed player again keeps one entry" {
    var list = PlayerList{};
    try testing.expect(list.add(":1.1", prefix ++ "one"));
    try testing.expect(list.add(":1.1", prefix ++ "one"));
    try testing.expectEqual(@as(usize, 1), list.count);
}
