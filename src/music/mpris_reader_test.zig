// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests of `mpris_reader.zig`, against a small player served on a private
//! bus in the same thread: the reader finds it, reads its track, follows a
//! change and notices it leaving.

const std = @import("std");
const testing = std.testing;
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const Interface = @import("../dbus/interface.zig").Interface;
const ExportedObject = @import("../dbus/object.zig").ExportedObject;
const test_bus_module = @import("../dbus/test_bus.zig");
const mpris_reader = @import("mpris_reader.zig");
const MprisReader = mpris_reader.MprisReader;

const player_name = mpris_reader.name_prefix ++ "test";

// What the test player reports.
var player_status: [:0]const u8 = "Playing";

fn getStatus(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendString(player_status);
}

fn getMetadata(_: ?*anyopaque, value: Message) anyerror!void {
    try value.openContainer(.array, "{sv}");
    try value.openContainer(.dict_entry, "sv");
    try value.appendString("xesam:title");
    try value.openContainer(.variant, "s");
    try value.appendString("Song");
    try value.closeContainer();
    try value.closeContainer();
    try value.openContainer(.dict_entry, "sv");
    try value.appendString("xesam:artist");
    try value.openContainer(.variant, "as");
    try value.appendStringArray(&.{ "Band", "Guest" });
    try value.closeContainer();
    try value.closeContainer();
    try value.openContainer(.dict_entry, "sv");
    try value.appendString("mpris:artUrl");
    try value.openContainer(.variant, "s");
    try value.appendString("file:///covers/a%20b.png");
    try value.closeContainer();
    try value.closeContainer();
    try value.closeContainer();
}

const player_interface: Interface = .{
    .name = mpris_reader.player_interface,
    .properties = &.{
        .{ .name = "PlaybackStatus", .signature = "s", .get = getStatus },
        .{ .name = "Metadata", .signature = "a{sv}", .get = getMetadata },
    },
};

fn hasTrack(context: ?*anyopaque) bool {
    const reader: *MprisReader = @ptrCast(@alignCast(context.?));
    return reader.players.reading().title.len != 0;
}

fn isPaused(context: ?*anyopaque) bool {
    const reader: *MprisReader = @ptrCast(@alignCast(context.?));
    return reader.players.reading().status == .paused;
}

fn hasNoPlayer(context: ?*anyopaque) bool {
    const reader: *MprisReader = @ptrCast(@alignCast(context.?));
    return reader.players.count == 0;
}

// Sends `PropertiesChanged` with the new `PlaybackStatus`.
fn announceStatus(bus: Bus, status: [:0]const u8) !void {
    const signal = try bus.newSignal(mpris_reader.object_path, "org.freedesktop.DBus.Properties", "PropertiesChanged");
    defer signal.unref();
    try signal.appendString(mpris_reader.player_interface);
    try signal.openContainer(.array, "{sv}");
    try signal.openContainer(.dict_entry, "sv");
    try signal.appendString("PlaybackStatus");
    try signal.openContainer(.variant, "s");
    try signal.appendString(status);
    try signal.closeContainer();
    try signal.closeContainer();
    try signal.closeContainer();
    try signal.appendStringArray(&.{});
    try bus.send(signal);
}

test "a bus without players shows none" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    const reader = try MprisReader.start(testing.allocator, try Bus.openAddress(test_bus.address()));
    defer reader.stop();

    try testing.expect(reader.takeChanged());
    try testing.expect(!reader.reading.available);
    try testing.expect(!reader.takeChanged());
    // Nobody to send to: nothing happens.
    reader.send(.play_pause);
}

test "a player is read, followed and forgotten when it leaves" {
    var test_bus: test_bus_module.TestBus = undefined;
    try test_bus.start(testing.io);
    defer test_bus.stop(testing.io);
    const player_bus = try Bus.openAddress(test_bus.address());
    var player_open = true;
    defer if (player_open) player_bus.close();
    _ = try player_bus.requestName(player_name);
    const object = try ExportedObject.create(testing.allocator, player_bus, mpris_reader.object_path, &player_interface, null);
    var object_alive = true;
    defer if (object_alive) object.destroy();
    player_status = "Playing";

    const reader = try MprisReader.start(testing.allocator, try Bus.openAddress(test_bus.address()));
    defer reader.stop();
    try test_bus_module.pumpUntilCheck(&.{ player_bus, reader.bus }, reader, hasTrack);

    try testing.expect(reader.takeChanged());
    const reading = reader.reading;
    try testing.expect(reading.available);
    try testing.expectEqual(.playing, reading.status);
    try testing.expectEqualStrings("Song", reading.title.slice());
    try testing.expectEqualStrings("Band", reading.artist.slice());
    try testing.expectEqualStrings("/covers/a b.png", reading.art_path.slice());

    try announceStatus(player_bus, "Paused");
    try test_bus_module.pumpUntilCheck(&.{ player_bus, reader.bus }, reader, isPaused);
    try testing.expect(reader.takeChanged());

    object.destroy();
    object_alive = false;
    player_bus.close();
    player_open = false;
    try test_bus_module.pumpUntilCheck(&.{reader.bus}, reader, hasNoPlayer);
    try testing.expect(reader.takeChanged());
    try testing.expect(!reader.reading.available);
}
