// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the music module into the loop: one slot for its own session bus,
//! open only while a bar shows `music`, the chosen player's state and cover
//! art handed to the bars, and the popout's buttons sent to the player.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const MprisReader = @import("../music/mpris_reader.zig").MprisReader;
const music_state = @import("../music/music_state.zig");
const CoverArt = @import("../music/cover_art.zig").CoverArt;
const poll_slot = @import("poll_slot.zig");

const log = std.log.scoped(.music);

/// The music module as a loop source (see `sources.zig` for the shape).
pub const MusicSource = struct {
    /// Poll slots this source needs: the session bus.
    pub const slot_count = 1;

    /// Owns the reader and the cover picture while they exist.
    allocator: std.mem.Allocator,
    reader: ?*MprisReader = null,
    /// Decoded only with popouts on, as only the card shows it.
    cover: CoverArt,
    popouts: bool = false,
    /// Set by `setPollFds` when the bus has work due without a readable fd.
    work_due: bool = false,
    /// True while the open control centre shows the media section.
    controls_wants_music: bool = false,

    /// A closed source; `sync` opens it when the config shows `music`.
    pub fn init(allocator: std.mem.Allocator) MusicSource {
        return .{ .allocator = allocator, .cover = CoverArt.init(allocator) };
    }

    /// Opens or closes the reader to match `config`.
    pub fn sync(self: *MusicSource, config: *const schema.Config) void {
        if (!config.bar.shows(.music) and !self.controls_wants_music) return self.close();
        self.popouts = config.bar.popouts;
        if (!self.popouts) self.cover.clear();
        if (self.reader != null) return;
        // `open` has logged why it failed; a reload tries again.
        const reader = MprisReader.open(self.allocator) catch return;
        self.reader = reader;
        _ = reader.takeChanged();
    }

    /// The chosen player's state; empty while the reader is not running.
    pub fn currentReading(self: *const MusicSource) music_state.Reading {
        const reader = self.reader orelse return .{};
        return reader.reading;
    }

    /// Takes whether the control centre shows the media section and opens
    /// or closes the reader to match.
    pub fn wantForControls(self: *MusicSource, wanted: bool, config: *const schema.Config) void {
        self.controls_wants_music = wanted;
        self.sync(config);
    }

    /// Stops the reader and drops the cover picture.
    pub fn close(self: *MusicSource) void {
        self.cover.clear();
        const reader = self.reader orelse return;
        reader.stop();
        self.reader = null;
    }

    /// Points the slot at the bus and returns how long `poll` may wait:
    /// forever unless the bus has work due.
    pub fn setPollFds(self: *MusicSource, slots: *[slot_count]posix.pollfd) i32 {
        slots[0].fd = poll_slot.unused_fd;
        self.work_due = false;
        const reader = self.reader orelse return poll_slot.wait_forever;
        // A failing bus is seen and handled by the next `process`.
        slots[0] = reader.pollFd() catch return self.dueNow();
        const timeout_ms = reader.timeoutMs() catch return self.dueNow();
        self.work_due = timeout_ms >= 0;
        return timeout_ms;
    }

    fn dueNow(self: *MusicSource) i32 {
        self.work_due = true;
        return 0;
    }

    /// Lets the reader handle its bus; true when the bars should be shown
    /// the music again. A broken bus closes the reader until the next reload.
    pub fn process(self: *MusicSource, slots: *const [slot_count]posix.pollfd) bool {
        const reader = self.reader orelse return false;
        if (slots[0].revents == 0 and !self.work_due) return false;
        reader.process() catch |err| {
            log.warn("music: stopped: {s}", .{@errorName(err)});
            self.close();
            return true;
        };
        const reading_changed = reader.takeChanged();
        const cover_changed = self.popouts and self.cover.refresh(reader.reading.art_path);
        return reading_changed or cover_changed;
    }

    /// Hands the bars the music and its cover; none while closed.
    pub fn show(self: *const MusicSource, bars: *BarSet) void {
        const reading = if (self.reader) |reader| reader.reading else music_state.Reading{};
        bars.showMusicCover(self.cover.cover());
        bars.update(.{ .music = reading });
    }

    /// Sends a popout button to the chosen player, if the reader runs.
    pub fn send(self: *MusicSource, control: music_state.Control) void {
        const reader = self.reader orelse return;
        reader.send(control);
    }
};

test "the default config leaves the music slot unused" {
    var source = MusicSource.init(std.testing.allocator);
    defer source.close();
    defer source.cover.deinit();
    var slots: [MusicSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    const config = schema.Config{};

    source.sync(&config);

    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    try std.testing.expectEqual(poll_slot.unused_fd, slots[0].fd);
    try std.testing.expect(!source.process(&slots));
    try std.testing.expect(source.reader == null);
}
