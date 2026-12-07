// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the volume and brightness display into the loop. While `[osd]
//! enabled` it follows the backlight (see `backlight_watcher.zig`), is told
//! the volume by the audio source, and keeps the hide countdown as the loop's
//! poll timeout. Off, it holds no descriptors and costs nothing. The panel
//! itself is drawn by the bars' `osd` (see `osd_panel.zig`). The backlight
//! watcher is also what the open control centre's brightness slider reads,
//! so it runs while either of them wants it, and only once.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const OsdView = @import("../osd/osd_panel.zig").View;
const Backlight = @import("../brightness/backlight.zig").Backlight;
const backlight_watcher = @import("../brightness/backlight_watcher.zig");
const BacklightWatcher = backlight_watcher.BacklightWatcher;
const percent_maths = @import("../brightness/percent.zig");
const audio_state = @import("../audio/audio_state.zig");
const osd_model = @import("../osd/osd_model.zig");
const poll_slot = @import("poll_slot.zig");
const nowMs = @import("../anim/monotonic.zig").nowMs;

const log = std.log.scoped(.osd);

/// The on-screen display as a loop source (see `sources.zig`).
pub const OsdSource = struct {
    /// Poll slots this source needs: the backlight watcher's.
    pub const slot_count = backlight_watcher.slot_count;

    io: std.Io,
    model: osd_model.Model = .{},
    /// True while `[osd] enabled`; the volume is followed from then on.
    active: bool = false,
    position: schema.OsdPosition = .bottom,
    backlight: ?Backlight = null,
    watcher: ?BacklightWatcher = null,
    /// The backlight settings the watcher was made for, to see a change.
    watched_for: ?struct { name: schema.Name, directory: schema.Path } = null,
    /// True while the open control centre shows the brightness.
    controls_wants_brightness: bool = false,
    /// The backlight level last read, for the control centre; null without
    /// a watched backlight.
    brightness_percent: ?u8 = null,

    /// A closed source; `sync` opens it.
    pub fn init(io: std.Io) OsdSource {
        return .{ .io = io };
    }

    /// Starts or stops following to match `config`.
    pub fn sync(self: *OsdSource, config: *const schema.Config) void {
        const osd = &config.osd;
        if (!osd.enabled and !self.controls_wants_brightness) return self.close();
        if (osd.enabled) self.activate(osd) else self.deactivate();
        self.syncBacklight(osd);
    }

    /// Takes whether the control centre needs the backlight and starts or
    /// stops following it to match.
    pub fn wantForControls(self: *OsdSource, wanted: bool, config: *const schema.Config) void {
        self.controls_wants_brightness = wanted;
        self.sync(config);
    }

    // The display itself is on: it follows the volume from now on.
    fn activate(self: *OsdSource, osd: *const schema.Osd) void {
        self.model.timeout_ms = osd.timeout_ms;
        self.position = osd.position;
        if (self.active) return;
        self.active = true;
        self.model.connect(.volume, nowMs());
    }

    // The display is off (the backlight may still be followed for the
    // control centre): forget what was shown.
    fn deactivate(self: *OsdSource) void {
        const was_shown = self.model.shown != null;
        if (self.active) self.model.disconnect(.volume);
        self.active = false;
        self.model.shown = null;
        if (was_shown) log.info("osd: hidden", .{});
    }

    /// Stops following and forgets what was shown. A panel that was up is
    /// gone with the next `show`, which the loop calls after every reload.
    pub fn close(self: *OsdSource) void {
        // First, while the shown panel is still known, so its hiding is logged.
        self.deactivate();
        self.closeWatcher();
    }

    /// Fills the watcher's slots, and returns the time left to hide the panel.
    pub fn setPollFds(self: *OsdSource, slots: *[slot_count]posix.pollfd) i32 {
        slots.* = @splat(poll_slot.empty);
        if (self.watcher) |*watcher| watcher.setPollFds(slots);
        return self.model.msUntilHide(nowMs()) orelse poll_slot.wait_forever;
    }

    /// Follows a backlight change and hides the panel when its time is up.
    /// True when the panel changed and `show` should hand it to the bars.
    pub fn process(self: *OsdSource, slots: *const [slot_count]posix.pollfd) bool {
        var changed = false;
        if (self.watcher) |*watcher| {
            if (watcher.takeChanged(slots)) changed = self.observeBrightness();
        }
        if (self.model.expire(nowMs())) {
            log.info("osd: hidden", .{});
            changed = true;
        }
        return changed;
    }

    /// Hands the panel (or its absence) to the bars.
    pub fn show(self: *const OsdSource, bars: *BarSet) void {
        const display = self.model.shown orelse return bars.showOverlay(.osd, @as(?OsdView, null));
        bars.showOverlay(.osd, @as(?OsdView, .{ .display = display, .position = self.position }));
    }

    /// The audio source saw the default sink's volume or mute change. True
    /// when the panel changed and `show` should hand it to the bars.
    pub fn observeVolume(self: *OsdSource, reading: audio_state.Reading) bool {
        if (!self.active or !reading.available) return false;
        const display = osd_model.Display{
            .kind = .volume,
            .percent = @intCast(@min(reading.percent, percent_maths.full_percent)),
            .muted = reading.muted,
        };
        if (!self.model.observe(display, nowMs())) return false;
        log.info("osd: show volume {d}{s}", .{ display.percent, if (display.muted) " muted" else "" });
        return true;
    }

    // Reads the backlight again; a half-written file is skipped, and the
    // next write to it wakes the watcher again. True when the panel changed.
    fn observeBrightness(self: *OsdSource) bool {
        const backlight = self.backlight orelse return false;
        const level = backlight.readLevel(self.io) catch return false;
        const display = osd_model.Display{
            .kind = .brightness,
            .percent = percent_maths.percentFromRaw(level.raw, level.max),
        };
        const level_changed = self.brightness_percent != display.percent;
        self.brightness_percent = display.percent;
        // Without the display only the control centre reads the level.
        if (!self.active) return level_changed;
        if (!self.model.observe(display, nowMs())) return false;
        log.info("osd: show brightness {d}", .{display.percent});
        return true;
    }

    // Opens (or reopens) the watcher when the backlight settings changed.
    fn syncBacklight(self: *OsdSource, osd: *const schema.Osd) void {
        if (self.watched_for) |before| {
            if (std.meta.eql(before.name, osd.backlight) and std.meta.eql(before.directory, osd.backlight_dir)) return;
        }
        self.closeWatcher();
        self.watched_for = .{ .name = osd.backlight, .directory = osd.backlight_dir };
        const backlight = Backlight.find(self.io, osd) orelse {
            log.info("osd: no backlight, brightness is not followed", .{});
            return;
        };
        self.watcher = BacklightWatcher.open(self.io, &backlight) orelse {
            log.info("osd: cannot watch {s}, brightness is not followed", .{backlight.name.slice()});
            return;
        };
        self.backlight = backlight;
        self.model.connect(.brightness, nowMs());
        _ = self.observeBrightness(); // the first reading is only a baseline
    }

    fn closeWatcher(self: *OsdSource) void {
        if (self.watcher) |*watcher| watcher.close(self.io);
        self.watcher = null;
        self.backlight = null;
        self.watched_for = null;
        self.brightness_percent = null;
        self.model.disconnect(.brightness);
    }
};

test "the default config opens nothing" {
    var source = OsdSource.init(std.testing.io);
    defer source.close();
    var slots: [OsdSource.slot_count]posix.pollfd = @splat(poll_slot.empty);

    source.sync(&schema.Config{});

    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    for (slots) |slot| try std.testing.expectEqual(poll_slot.unused_fd, slot.fd);
    try std.testing.expect(!source.process(&slots));
}

test "a volume change is ignored while the OSD is off" {
    var source = OsdSource.init(std.testing.io);
    try std.testing.expect(!source.observeVolume(.{ .available = true, .percent = 30 }));
    try std.testing.expect(!source.observeVolume(.{ .available = true, .percent = 40 }));
    try std.testing.expect(source.model.shown == null);
}

test "enabled without a backlight follows only the volume" {
    var source = OsdSource.init(std.testing.io);
    defer source.close();
    var config = schema.Config{};
    config.osd.enabled = true;
    config.osd.backlight_dir = try schema.Path.of(".zig-cache/tmp/no-such-backlights");

    source.sync(&config);

    try std.testing.expect(source.active);
    try std.testing.expect(source.watcher == null);
}

test "turning the OSD off hides a shown panel at once" {
    var source = OsdSource.init(std.testing.io);
    defer source.close();
    var config = schema.Config{};
    config.osd.enabled = true;
    config.osd.backlight_dir = try schema.Path.of(".zig-cache/tmp/no-such-backlights");
    source.sync(&config);
    // Start the volume tracker past its grace period, so changes show.
    source.model.connect(.volume, nowMs() - osd_model.grace_ms);
    _ = source.observeVolume(.{ .available = true, .percent = 30 });
    try std.testing.expect(source.observeVolume(.{ .available = true, .percent = 40 }));

    config.osd.enabled = false;
    source.sync(&config);

    try std.testing.expect(source.model.shown == null);
    try std.testing.expect(source.model.msUntilHide(nowMs()) == null);
}
