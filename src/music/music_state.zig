// SPDX-License-Identifier: GPL-3.0-or-later
//! What the music module and its popout show: the chosen MPRIS player's
//! playback status and track. Plain values with fixed buffers, so the bars
//! can keep a copy and compare it to see whether to repaint.

const std = @import("std");
const FixedText = @import("fixed_text.zig").FixedText;

/// Longest title or artist kept, in bytes; the bar fits it far shorter.
pub const text_capacity = 128;
/// Longest cover-art file path kept, in bytes.
pub const path_capacity = 255;
/// Room for `labelText`: title, separator and artist.
pub const label_capacity = 2 * text_capacity + separator.len;
/// Room for `lengthText`, such as "999:59:59".
pub const length_capacity = 16;

pub const Text = FixedText(text_capacity);
pub const ArtPath = FixedText(path_capacity);

/// Between the title and the artist on the bar.
const separator = " - ";
/// The only cover-art URLs read: local files.
const file_scheme = "file://";
const microseconds_per_second = 1_000_000;
const seconds_per_minute = 60;
const seconds_per_hour = 3600;

/// MPRIS `PlaybackStatus`.
pub const Status = enum {
    stopped,
    paused,
    playing,

    /// Reads MPRIS's "Playing", "Paused" or "Stopped"; anything else is
    /// taken as stopped.
    pub fn fromText(text: []const u8) Status {
        if (std.mem.eql(u8, text, "Playing")) return .playing;
        if (std.mem.eql(u8, text, "Paused")) return .paused;
        return .stopped;
    }
};

/// The buttons of the popout, which are MPRIS `Player` methods.
pub const Control = enum {
    previous,
    play_pause,
    next,

    /// The MPRIS method the control calls.
    pub fn member(self: Control) [:0]const u8 {
        return switch (self) {
            .previous => "Previous",
            .play_pause => "PlayPause",
            .next => "Next",
        };
    }
};

/// The chosen player's state.
pub const Reading = struct {
    /// False when no MPRIS player is on the bus; the module is then hidden.
    available: bool = false,
    status: Status = .stopped,
    title: Text = .{},
    artist: Text = .{},
    /// Track length in microseconds (`mpris:length`); 0 when unknown.
    length_us: i64 = 0,
    /// A local cover-art file from `mpris:artUrl`; empty otherwise.
    art_path: ArtPath = .{},

    /// Forgets the track, as a new `Metadata` replaces all of it.
    pub fn clearTrack(self: *Reading) void {
        self.title = .{};
        self.artist = .{};
        self.length_us = 0;
        self.art_path = .{};
    }

    /// "title - artist", or whichever of the two is known.
    pub fn labelText(self: *const Reading, buffer: *[label_capacity]u8) []const u8 {
        const title = self.title.slice();
        const artist = self.artist.slice();
        if (artist.len == 0) return title;
        if (title.len == 0) return artist;
        return std.fmt.bufPrint(buffer, "{s}{s}{s}", .{ title, separator, artist }) catch unreachable;
    }

    /// The icon the bar shows: what pressing play-pause would do.
    pub fn iconName(self: *const Reading) []const u8 {
        return if (self.status == .playing) "pause" else "play_arrow";
    }

    /// Takes `mpris:artUrl`; only a `file://` URL is kept, as a path.
    pub fn setArtUrl(self: *Reading, url: []const u8) void {
        var buffer: [path_capacity]u8 = undefined;
        const path = artPathFromUrl(url, &buffer) orelse return;
        self.art_path.set(path);
    }
};

/// The file path in a `file://` URL, with `%XX` escapes decoded; null for
/// any other URL or a path that does not fit `buffer`.
pub fn artPathFromUrl(url: []const u8, buffer: []u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, url, file_scheme)) return null;
    const encoded = url[file_scheme.len..];
    var len: usize = 0;
    var index: usize = 0;
    while (index < encoded.len) : (len += 1) {
        if (len == buffer.len) return null;
        buffer[len] = encoded[index];
        index += 1;
        if (buffer[len] != '%' or index + 2 > encoded.len) continue;
        buffer[len] = std.fmt.parseInt(u8, encoded[index..][0..2], 16) catch continue;
        index += 2;
    }
    if (len == 0) return null;
    return buffer[0..len];
}

/// A track length as "m:ss", or "h:mm:ss" from an hour up.
pub fn lengthText(length_us: i64, buffer: *[length_capacity]u8) []const u8 {
    const seconds = @divTrunc(@max(length_us, 0), microseconds_per_second);
    const hours = @divTrunc(seconds, seconds_per_hour);
    const minutes = @divTrunc(@rem(seconds, seconds_per_hour), seconds_per_minute);
    const rest = @rem(seconds, seconds_per_minute);
    if (hours == 0) return std.fmt.bufPrint(buffer, "{d}:{d:0>2}", .{ minutes, rest }) catch unreachable;
    return std.fmt.bufPrint(buffer, "{d}:{d:0>2}:{d:0>2}", .{ hours, minutes, rest }) catch unreachable;
}

test "the status is read from MPRIS's words" {
    try std.testing.expectEqual(Status.playing, Status.fromText("Playing"));
    try std.testing.expectEqual(Status.paused, Status.fromText("Paused"));
    try std.testing.expectEqual(Status.stopped, Status.fromText("Stopped"));
    try std.testing.expectEqual(Status.stopped, Status.fromText("bogus"));
}

test "the label joins title and artist" {
    var buffer: [label_capacity]u8 = undefined;
    var reading = Reading{ .title = Text.of("Song"), .artist = Text.of("Band") };
    try std.testing.expectEqualStrings("Song - Band", reading.labelText(&buffer));
    reading.artist = .{};
    try std.testing.expectEqualStrings("Song", reading.labelText(&buffer));
    reading.title = .{};
    reading.artist = Text.of("Band");
    try std.testing.expectEqualStrings("Band", reading.labelText(&buffer));
}

test "only file URLs become cover paths, with escapes decoded" {
    var buffer: [path_capacity]u8 = undefined;
    try std.testing.expectEqualStrings("/tmp/my cover.png", artPathFromUrl("file:///tmp/my%20cover.png", &buffer).?);
    try std.testing.expectEqualStrings("/a%zz", artPathFromUrl("file:///a%zz", &buffer).?);
    try std.testing.expect(artPathFromUrl("https://example.org/a.png", &buffer) == null);
    try std.testing.expect(artPathFromUrl("file://", &buffer) == null);
    var small: [4]u8 = undefined;
    try std.testing.expect(artPathFromUrl("file:///long/path", &small) == null);
}

test "a length reads as minutes and seconds" {
    var buffer: [length_capacity]u8 = undefined;
    try std.testing.expectEqualStrings("3:05", lengthText(185 * microseconds_per_second, &buffer));
    try std.testing.expectEqualStrings("1:01:01", lengthText(3661 * microseconds_per_second, &buffer));
    try std.testing.expectEqualStrings("0:00", lengthText(-5, &buffer));
}

test "the controls name MPRIS methods" {
    try std.testing.expectEqualStrings("PlayPause", Control.play_pause.member());
    try std.testing.expectEqualStrings("pause", (Reading{ .status = .playing }).iconName());
}
