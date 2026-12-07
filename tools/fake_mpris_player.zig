// SPDX-License-Identifier: GPL-3.0-or-later
//! `fake-mpris-player`: a stand-in media player for the music checks. It
//! claims `org.mpris.MediaPlayer2.fake` on the session bus (the one
//! `DBUS_SESSION_BUS_ADDRESS` names) and serves `PlaybackStatus` and
//! `Metadata` on `/org/mpris/MediaPlayer2`. It starts playing "First Song"
//! by "Test Band" and changes on stdin lines, announcing each change:
//!   `status Playing|Paused|Stopped`, `track <title>|<artist>[|<art url>]`
//! `PlayPause`, `Play`, `Pause`, `Next` and `Previous` log a line; the first
//! three also change the status.
//! Usage: fake-mpris-player [art url of the first track]

const std = @import("std");
const dbus = @import("dbus");
const Bus = dbus.Bus;
const Message = dbus.Message;

const service_name = "org.mpris.MediaPlayer2.fake";
const object_path = "/org/mpris/MediaPlayer2";
const player_interface_name = "org.mpris.MediaPlayer2.Player";
const properties_interface_name = "org.freedesktop.DBus.Properties";
const usage_text = "Usage: fake-mpris-player [art url]\n";
const usage_status = 2;
const failure_status = 1;
const line_capacity = 512;
const text_capacity = 256;
const stdin_fd = 0;
/// Every track is three and a half minutes long, in microseconds.
const track_length_us: i64 = 210_000_000;

/// A text kept in a global buffer, zero-terminated for the bus.
const Text = struct {
    bytes: [text_capacity + 1]u8 = @splat(0),
    len: usize = 0,

    fn set(self: *Text, text: []const u8) void {
        const len = @min(text.len, text_capacity);
        @memcpy(self.bytes[0..len], text[0..len]);
        self.bytes[len] = 0;
        self.len = len;
    }

    fn slice(self: *const Text) [:0]const u8 {
        return self.bytes[0..self.len :0];
    }
};

var status: [:0]const u8 = "Playing";
var title: Text = .{};
var artist: Text = .{};
var art_url: Text = .{};
/// The bus, for changes made by a method call; set once it is open.
var announce_bus: ?Bus = null;

/// Claims the name, exports the player and serves until killed.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 2) return usage(init.io);
    title.set("First Song");
    artist.set("Test Band");
    if (args.len == 2) art_url.set(args[1]);

    const bus = Bus.openSession() catch |err| {
        std.log.err("cannot open the session bus: {s}", .{@errorName(err)});
        return failure_status;
    };
    defer bus.close();
    announce_bus = bus;
    if (try bus.requestName(service_name) != .owned) {
        std.log.err("{s} is already taken", .{service_name});
        return failure_status;
    }
    const player = try dbus.ExportedObject.create(init.gpa, bus, object_path, &player_interface, null);
    defer player.destroy();
    try serve(bus);
    return 0;
}

fn usage(io: std.Io) !u8 {
    try std.Io.File.stderr().writeStreamingAll(io, usage_text);
    return usage_status;
}

// Waits for bus traffic and stdin lines until killed. Once stdin closes it
// only serves the bus.
fn serve(bus: Bus) !void {
    var stdin_open = true;
    var line_buffer: [line_capacity]u8 = undefined;
    var line_len: usize = 0;
    while (true) {
        var poll_fds = [_]std.posix.pollfd{
            .{ .fd = try bus.fd(), .events = try bus.events(), .revents = 0 },
            .{ .fd = if (stdin_open) stdin_fd else -1, .events = std.posix.POLL.IN, .revents = 0 },
        };
        const timeout_ms = try bus.timeoutMs() orelse -1;
        _ = try std.posix.poll(&poll_fds, timeout_ms);
        try bus.process();
        if (poll_fds[1].revents == 0) continue;
        const count = try std.posix.read(stdin_fd, line_buffer[line_len..]);
        if (count == 0) {
            stdin_open = false;
            continue;
        }
        line_len = try handleLines(bus, &line_buffer, line_len + count);
    }
}

// Applies every complete line in the buffer and returns how many bytes of an
// unfinished line remain at its start.
fn handleLines(bus: Bus, buffer: *[line_capacity]u8, len: usize) !usize {
    var start: usize = 0;
    while (std.mem.indexOfScalarPos(u8, buffer[0..len], start, '\n')) |end| {
        try applyLine(bus, buffer[start..end]);
        start = end + 1;
    }
    const rest = len - start;
    std.mem.copyForwards(u8, buffer[0..rest], buffer[start..len]);
    // A line that fills the buffer without ending is garbage; drop it.
    return if (rest == line_capacity) 0 else rest;
}

/// The change one line asks for.
const Command = union(enum) {
    status: [:0]const u8,
    /// "title|artist" or "title|artist|art url".
    track: []const u8,
};

/// Reads `status <word>` or `track <fields>`; null for anything else.
fn parseCommand(line: []const u8) ?Command {
    const space = std.mem.indexOfScalar(u8, line, ' ') orelse return null;
    const verb = line[0..space];
    const argument = line[space + 1 ..];
    if (std.mem.eql(u8, verb, "track")) return .{ .track = argument };
    if (!std.mem.eql(u8, verb, "status")) return null;
    for ([_][:0]const u8{ "Playing", "Paused", "Stopped" }) |word| {
        if (std.mem.eql(u8, argument, word)) return .{ .status = word };
    }
    return null;
}

fn applyLine(bus: Bus, line: []const u8) !void {
    const command = parseCommand(line) orelse return;
    switch (command) {
        .status => |word| try setStatus(bus, word),
        .track => |fields| {
            var parts = std.mem.splitScalar(u8, fields, '|');
            title.set(parts.first());
            artist.set(parts.next() orelse "");
            art_url.set(parts.next() orelse "");
            std.log.info("fake: track {s}", .{title.slice()});
            try announce(bus, .metadata);
        },
    }
}

fn setStatus(bus: Bus, word: [:0]const u8) !void {
    status = word;
    std.log.info("fake: status {s}", .{word});
    try announce(bus, .status);
}

/// Which property a `PropertiesChanged` carries.
const Changed = enum { status, metadata };

fn announce(bus: Bus, changed: Changed) !void {
    const signal = try bus.newSignal(object_path, properties_interface_name, "PropertiesChanged");
    defer signal.unref();
    try signal.appendString(player_interface_name);
    try signal.openContainer(.array, "{sv}");
    try signal.openContainer(.dict_entry, "sv");
    switch (changed) {
        .status => {
            try signal.appendString("PlaybackStatus");
            try signal.openContainer(.variant, "s");
            try signal.appendString(status);
        },
        .metadata => {
            try signal.appendString("Metadata");
            try signal.openContainer(.variant, "a{sv}");
            try appendMetadata(signal);
        },
    }
    try signal.closeContainer();
    try signal.closeContainer();
    try signal.closeContainer();
    try signal.appendStringArray(&.{});
    try bus.send(signal);
}

fn appendMetadata(message: Message) !void {
    try message.openContainer(.array, "{sv}");
    try appendStringEntry(message, "xesam:title", title.slice());
    try message.openContainer(.dict_entry, "sv");
    try message.appendString("xesam:artist");
    try message.openContainer(.variant, "as");
    try message.appendStringArray(&.{artist.slice()});
    try message.closeContainer();
    try message.closeContainer();
    try message.openContainer(.dict_entry, "sv");
    try message.appendString("mpris:length");
    try message.openContainer(.variant, "x");
    try message.appendInt64(track_length_us);
    try message.closeContainer();
    try message.closeContainer();
    if (art_url.len != 0) try appendStringEntry(message, "mpris:artUrl", art_url.slice());
    try message.closeContainer();
}

fn appendStringEntry(message: Message, name: [:0]const u8, value: [:0]const u8) !void {
    try message.openContainer(.dict_entry, "sv");
    try message.appendString(name);
    try message.openContainer(.variant, "s");
    try message.appendString(value);
    try message.closeContainer();
    try message.closeContainer();
}

// ---- methods and property getters ----

fn getStatus(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendString(status);
}

fn getMetadata(_: ?*anyopaque, value: Message) anyerror!void {
    try appendMetadata(value);
}

fn playPause(_: ?*anyopaque, _: Message, _: Message) anyerror!void {
    std.log.info("fake: PlayPause", .{});
    const toggled: [:0]const u8 = if (std.mem.eql(u8, status, "Playing")) "Paused" else "Playing";
    if (announce_bus) |bus| try setStatus(bus, toggled);
}

fn play(_: ?*anyopaque, _: Message, _: Message) anyerror!void {
    std.log.info("fake: Play", .{});
    if (announce_bus) |bus| try setStatus(bus, "Playing");
}

fn pause(_: ?*anyopaque, _: Message, _: Message) anyerror!void {
    std.log.info("fake: Pause", .{});
    if (announce_bus) |bus| try setStatus(bus, "Paused");
}

fn next(_: ?*anyopaque, _: Message, _: Message) anyerror!void {
    std.log.info("fake: Next", .{});
}

fn previous(_: ?*anyopaque, _: Message, _: Message) anyerror!void {
    std.log.info("fake: Previous", .{});
}

const player_interface: dbus.Interface = .{
    .name = player_interface_name,
    .methods = &.{
        .{ .name = "PlayPause", .handler = playPause },
        .{ .name = "Play", .handler = play },
        .{ .name = "Pause", .handler = pause },
        .{ .name = "Next", .handler = next },
        .{ .name = "Previous", .handler = previous },
    },
    .properties = &.{
        .{ .name = "PlaybackStatus", .signature = "s", .get = getStatus },
        .{ .name = "Metadata", .signature = "a{sv}", .get = getMetadata },
    },
};

test "lines are read as commands" {
    try std.testing.expectEqualStrings("Paused", parseCommand("status Paused").?.status);
    try std.testing.expectEqualStrings("A|B", parseCommand("track A|B").?.track);
    try std.testing.expect(parseCommand("status Bogus") == null);
    try std.testing.expect(parseCommand("status") == null);
    try std.testing.expect(parseCommand("skip 1") == null);
}
