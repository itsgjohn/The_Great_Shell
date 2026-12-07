// SPDX-License-Identifier: GPL-3.0-or-later
//! Follows the MPRIS media players on the session bus: which
//! `org.mpris.MediaPlayer2.*` names exist (`ListNames`, then
//! `NameOwnerChanged`), and each player's `PlaybackStatus` and `Metadata`
//! (`GetAll`, then `PropertiesChanged` on `/org/mpris/MediaPlayer2`). The
//! bar shows the player `PlayerList` chooses. The reader owns its own bus
//! connection, which exists only while a bar shows `music`.

const std = @import("std");
const posix = std.posix;
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const callbacks = @import("../dbus/callbacks.zig");
const properties = @import("../dbus/properties.zig");
const music_state = @import("music_state.zig");
const player_list = @import("player_list.zig");

const Reading = music_state.Reading;
const log = std.log.scoped(.music);

/// Every MPRIS player's bus name starts with this.
pub const name_prefix = "org.mpris.MediaPlayer2.";
/// Where every MPRIS player serves its objects.
pub const object_path = "/org/mpris/MediaPlayer2";
/// The interface with the playback state and the controls.
pub const player_interface = "org.mpris.MediaPlayer2.Player";

const daemon_name = "org.freedesktop.DBus";
const daemon_path = "/org/freedesktop/DBus";
const properties_interface = "org.freedesktop.DBus.Properties";

const owner_rule = "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus'," ++
    "member='NameOwnerChanged',arg0namespace='org.mpris.MediaPlayer2'";
// Players have no common sender name, so the path and interface pick them.
const changes_rule = "type='signal',interface='org.freedesktop.DBus.Properties',member='PropertiesChanged'," ++
    "path='/org/mpris/MediaPlayer2',arg0='org.mpris.MediaPlayer2.Player'";

/// The music reading, kept up to date from the session bus. On the heap
/// because the bus calls back into it; make with `open` or `start`, free
/// with `stop`.
pub const MprisReader = struct {
    allocator: std.mem.Allocator,
    bus: Bus,
    property_listener: properties.Listener,
    metadata_listener: properties.Listener,
    owner_match: *callbacks.Match,
    changes_match: *callbacks.Match,
    players: player_list.PlayerList = .{},
    /// The player whose properties are being delivered right now.
    current: ?*player_list.Player = null,
    /// The reading last handed out by `takeChanged`.
    reading: Reading = .{},
    /// False until the first reading was logged.
    published: bool = false,

    /// Connects to the session bus and starts following the players.
    /// Fails (after logging why) when there is no session bus.
    pub fn open(allocator: std.mem.Allocator) !*MprisReader {
        const bus = Bus.openSession() catch |err| {
            log.warn("music: no session bus ({s}), the module stays hidden", .{@errorName(err)});
            return err;
        };
        return start(allocator, bus) catch |err| {
            log.warn("music: cannot follow media players: {s}", .{@errorName(err)});
            return err;
        };
    }

    /// Follows the players on `bus`, which the reader owns from now on
    /// (also when this fails).
    pub fn start(allocator: std.mem.Allocator, bus: Bus) !*MprisReader {
        errdefer bus.close();
        const self = try allocator.create(MprisReader);
        errdefer allocator.destroy(self);
        self.* = .{
            .allocator = allocator,
            .bus = bus,
            .property_listener = .{ .context = self, .onProperty = onProperty, .onDone = onPropertiesDone },
            .metadata_listener = .{ .context = self, .onProperty = onMetadataEntry, .onDone = ignoreDone },
            .owner_match = undefined,
            .changes_match = undefined,
        };
        // Watch first, so a player appearing during the listing is not lost.
        self.owner_match = try callbacks.addMatch(allocator, bus, owner_rule, onOwnerChanged, self);
        errdefer self.owner_match.remove();
        self.changes_match = try callbacks.addMatch(allocator, bus, changes_rule, onPropertiesChanged, self);
        errdefer self.changes_match.remove();
        try self.listPlayers();
        return self;
    }

    /// Stops following the bus, closes it and frees the reader. Closing the
    /// bus drops replies still on their way, so none can reach a freed reader.
    pub fn stop(self: *MprisReader) void {
        self.owner_match.remove();
        self.changes_match.remove();
        self.bus.close();
        self.allocator.destroy(self);
    }

    /// What to `poll` for on the bus right now.
    pub fn pollFd(self: *const MprisReader) !posix.pollfd {
        return .{ .fd = try self.bus.fd(), .events = try self.bus.events(), .revents = 0 };
    }

    /// How long `poll` may wait before the bus needs `process`; -1 when it
    /// has nothing pending.
    pub fn timeoutMs(self: *const MprisReader) !i32 {
        return try self.bus.timeoutMs() orelse -1;
    }

    /// Handles what arrived on the bus. An error means the bus is gone.
    pub fn process(self: *MprisReader) !void {
        try self.bus.process();
    }

    /// Returns whether the reading changed since the last call, logging
    /// each new one.
    pub fn takeChanged(self: *MprisReader) bool {
        const next = self.players.reading();
        if (self.published and std.meta.eql(next, self.reading)) return false;
        self.published = true;
        self.reading = next;
        logReading(next);
        return true;
    }

    /// Sends `control` to the chosen player. Best effort: a player that
    /// refuses is logged when it answers.
    pub fn send(self: *MprisReader, control: music_state.Control) void {
        const player = self.players.chosen() orelse return;
        log.info("music: {s}", .{@tagName(control)});
        self.callPlayer(player.unique_name.slice(), control.member()) catch |err| {
            log.warn("music: cannot send {s}: {s}", .{ control.member(), @errorName(err) });
        };
    }

    fn callPlayer(self: *MprisReader, destination: [:0]const u8, member: [:0]const u8) !void {
        const call = try self.bus.newMethodCall(destination, object_path, player_interface, member);
        defer call.unref();
        try callbacks.callAsync(self.allocator, self.bus, call, onControlReply, null);
    }

    // The players already on the bus when the reader starts.
    fn listPlayers(self: *MprisReader) !void {
        const request = try self.bus.newMethodCall(daemon_name, daemon_path, daemon_name, "ListNames");
        defer request.unref();
        const reply = try self.bus.call(request);
        defer reply.unref();
        _ = try reply.enterContainer(.array, "s");
        while (try reply.nextArrayString()) |name| {
            if (!std.mem.startsWith(u8, name, name_prefix)) continue;
            // A player that left in the meantime is simply not added.
            const owner = self.ownerOf(name) catch continue;
            self.addPlayer(owner.slice(), name);
        }
    }

    // The unique name of the connection that owns `name`, copied out of the
    // reply before it is freed.
    fn ownerOf(self: *MprisReader, name: [:0]const u8) !player_list.BusName {
        const request = try self.bus.newMethodCall(daemon_name, daemon_path, daemon_name, "GetNameOwner");
        defer request.unref();
        try request.appendString(name);
        const reply = try self.bus.call(request);
        defer reply.unref();
        return player_list.BusName.of(try reply.readString());
    }

    // Lists the player and asks for its properties; the reply fills it in.
    fn addPlayer(self: *MprisReader, unique_name: []const u8, bus_name: []const u8) void {
        if (!self.players.add(unique_name, bus_name)) {
            log.warn("music: too many players, {s} is ignored", .{bus_name});
            return;
        }
        self.requestProperties(unique_name) catch |err| {
            log.warn("music: cannot read {s}: {s}", .{ bus_name, @errorName(err) });
        };
    }

    fn requestProperties(self: *MprisReader, unique_name: []const u8) !void {
        const destination = player_list.BusName.of(unique_name);
        const call = try self.bus.newMethodCall(destination.slice(), object_path, properties_interface, "GetAll");
        defer call.unref();
        try call.appendString(player_interface);
        try callbacks.callAsync(self.allocator, self.bus, call, onPropertiesReply, self);
    }

    // The reply carries the player's unique name as its sender.
    fn onPropertiesReply(context: ?*anyopaque, reply: Message) void {
        const self: *MprisReader = @ptrCast(@alignCast(context.?));
        if (reply.errorName()) |name| return log.debug("music: a player answered {s}", .{name});
        self.deliverFrom(reply);
    }

    fn onPropertiesChanged(context: ?*anyopaque, message: Message) void {
        const self: *MprisReader = @ptrCast(@alignCast(context.?));
        _ = message.readString() catch return;
        self.deliverFrom(message);
    }

    // Hands the `a{sv}` in `message` to the player that sent it.
    fn deliverFrom(self: *MprisReader, message: Message) void {
        const sender = message.sender() orelse return;
        self.current = self.players.find(sender) orelse return;
        defer self.current = null;
        // A malformed message is not ours to repair; the next one will do.
        properties.deliver(message, &self.property_listener) catch return;
    }

    // `NameOwnerChanged` carries (name, old owner, new owner); an empty
    // owner means none.
    fn onOwnerChanged(context: ?*anyopaque, message: Message) void {
        const self: *MprisReader = @ptrCast(@alignCast(context.?));
        const name = message.readString() catch return;
        const old_owner = message.readString() catch return;
        const new_owner = message.readString() catch return;
        if (!std.mem.startsWith(u8, name, name_prefix)) return;
        if (old_owner.len != 0) self.players.remove(old_owner, name);
        if (new_owner.len != 0) self.addPlayer(new_owner, name);
    }

    fn onProperty(context: ?*anyopaque, name: []const u8, value: Message) void {
        const self: *MprisReader = @ptrCast(@alignCast(context.?));
        const player = self.current orelse return;
        // A value of an unexpected type is skipped: the player is not ours.
        if (std.mem.eql(u8, name, "PlaybackStatus")) {
            player.reading.status = music_state.Status.fromText(value.readString() catch return);
        } else if (std.mem.eql(u8, name, "Metadata")) {
            player.reading.clearTrack();
            properties.deliver(value, &self.metadata_listener) catch return;
        }
    }

    fn onPropertiesDone(context: ?*anyopaque) void {
        const self: *MprisReader = @ptrCast(@alignCast(context.?));
        const player = self.current orelse return;
        player.ready = true;
        self.players.markActive(player);
    }

    fn onMetadataEntry(context: ?*anyopaque, name: []const u8, value: Message) void {
        const self: *MprisReader = @ptrCast(@alignCast(context.?));
        const reading = &(self.current orelse return).reading;
        if (std.mem.eql(u8, name, "xesam:title")) {
            reading.title.set(value.readString() catch return);
        } else if (std.mem.eql(u8, name, "xesam:artist")) {
            reading.artist.set(firstString(value) orelse return);
        } else if (std.mem.eql(u8, name, "mpris:length")) {
            reading.length_us = value.readInt64() catch return;
        } else if (std.mem.eql(u8, name, "mpris:artUrl")) {
            reading.setArtUrl(value.readString() catch return);
        }
    }

    fn ignoreDone(_: ?*anyopaque) void {
        // The whole `Metadata` ends with the property group's `onDone`.
    }
};

// The first entry of the string array `value` is on; null when it is empty
// or of another type.
fn firstString(value: Message) ?[]const u8 {
    const entered = value.enterContainer(.array, "s") catch return null;
    if (!entered) return null;
    const first = value.nextArrayString() catch null;
    // The rest of the array is skipped here, so the caller's exit leaves the
    // variant and not the array; a failure leaves the message unusable
    // anyway, and the caller's next read then fails too.
    value.exitContainer() catch {};
    return first;
}

// Controls answer with nothing or an error; only the error is of interest.
fn onControlReply(_: ?*anyopaque, reply: Message) void {
    const name = reply.errorName() orelse return;
    log.warn("music: the player refused: {s}", .{name});
}

fn logReading(reading: Reading) void {
    if (!reading.available) return log.info("music: no player", .{});
    var buffer: [music_state.label_capacity]u8 = undefined;
    log.info("music: {s} {s}", .{ @tagName(reading.status), reading.labelText(&buffer) });
}
