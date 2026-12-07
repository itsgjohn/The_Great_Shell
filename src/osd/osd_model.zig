// SPDX-License-Identifier: GPL-3.0-or-later
//! What the on-screen display shows and when: a pure model with no windows
//! and no clock of its own (the caller passes the time), so the rules are
//! tested alone. A change shows the panel and starts the hide countdown; the
//! first reading of a source and anything within the grace period after it
//! connects is only remembered, so logging in does not flash the panel.

const std = @import("std");

/// What a panel can be about.
pub const Kind = enum { volume, brightness };

/// How long after a source connects its readings are not shown.
pub const grace_ms: i64 = 700;

/// One value the panel shows.
pub const Display = struct {
    kind: Kind,
    percent: u8,
    muted: bool = false,
};

// What is known about one source.
const Tracker = struct {
    /// Readings before this time are remembered, not shown.
    grace_until_ms: i64 = 0,
    /// The last reading seen; null until the first one.
    last: ?Display = null,
};

/// The display's state.
pub const Model = struct {
    /// How long the panel stays after the last change.
    timeout_ms: u32 = 1500,
    volume: Tracker = .{},
    brightness: Tracker = .{},
    /// The panel now on screen; null while hidden.
    shown: ?Display = null,
    hide_at_ms: i64 = 0,

    /// A source (re)connected at `now_ms`: its next readings are a baseline.
    pub fn connect(self: *Model, kind: Kind, now_ms: i64) void {
        self.tracker(kind).* = .{ .grace_until_ms = now_ms + grace_ms };
    }

    /// A source went away; the panel for it goes with it.
    pub fn disconnect(self: *Model, kind: Kind) void {
        self.tracker(kind).* = .{};
        const current = self.shown orelse return;
        if (current.kind == kind) self.shown = null;
    }

    /// Takes a reading. True when the panel must be shown (or updated) with
    /// `display`: it differs from the last reading, and is neither the first
    /// nor inside the grace period. Showing restarts the countdown.
    pub fn observe(self: *Model, display: Display, now_ms: i64) bool {
        const known = self.tracker(display.kind);
        const previous = known.last;
        known.last = display;
        const baseline = previous orelse return false;
        if (now_ms < known.grace_until_ms) return false;
        if (std.meta.eql(baseline, display)) return false;
        self.shown = display;
        self.hide_at_ms = now_ms + self.timeout_ms;
        return true;
    }

    /// Milliseconds until the panel must hide, or null while it is hidden.
    pub fn msUntilHide(self: *const Model, now_ms: i64) ?i32 {
        if (self.shown == null) return null;
        const left = @max(self.hide_at_ms - now_ms, 0);
        return @intCast(@min(left, std.math.maxInt(i32)));
    }

    /// Hides the panel when its time is up; true when it just hid.
    pub fn expire(self: *Model, now_ms: i64) bool {
        if (self.shown == null or now_ms < self.hide_at_ms) return false;
        self.shown = null;
        return true;
    }

    fn tracker(self: *Model, kind: Kind) *Tracker {
        return switch (kind) {
            .volume => &self.volume,
            .brightness => &self.brightness,
        };
    }
};

const test_start_ms: i64 = 10_000;

fn brightnessOf(percent: u8) Display {
    return .{ .kind = .brightness, .percent = percent };
}

test "the first reading is only remembered" {
    var model = Model{};
    model.connect(.brightness, test_start_ms);
    try std.testing.expect(!model.observe(brightnessOf(50), test_start_ms + grace_ms + 1));
    try std.testing.expect(model.shown == null);
}

test "a change inside the grace period is not shown" {
    var model = Model{};
    model.connect(.brightness, test_start_ms);
    try std.testing.expect(!model.observe(brightnessOf(50), test_start_ms + 10));
    try std.testing.expect(!model.observe(brightnessOf(60), test_start_ms + grace_ms - 1));
    try std.testing.expect(model.shown == null);
}

test "a change after the grace period shows the panel" {
    var model = Model{};
    model.connect(.brightness, test_start_ms);
    _ = model.observe(brightnessOf(50), test_start_ms + 10);
    const later = test_start_ms + grace_ms + 100;
    try std.testing.expect(model.observe(brightnessOf(40), later));
    try std.testing.expectEqual(brightnessOf(40), model.shown.?);
}

test "the same reading again shows nothing" {
    var model = Model{};
    model.connect(.brightness, test_start_ms);
    _ = model.observe(brightnessOf(50), test_start_ms);
    try std.testing.expect(!model.observe(brightnessOf(50), test_start_ms + 5000));
}

test "the panel hides after the timeout and a new change restarts it" {
    var model = Model{ .timeout_ms = 1000 };
    model.connect(.volume, test_start_ms);
    _ = model.observe(.{ .kind = .volume, .percent = 30 }, test_start_ms);
    const first = test_start_ms + 2000;
    try std.testing.expect(model.observe(.{ .kind = .volume, .percent = 40 }, first));
    try std.testing.expectEqual(@as(?i32, 1000), model.msUntilHide(first));
    try std.testing.expect(!model.expire(first + 999));

    try std.testing.expect(model.observe(.{ .kind = .volume, .percent = 45, .muted = true }, first + 900));
    try std.testing.expect(!model.expire(first + 1000));
    try std.testing.expect(model.expire(first + 1900));
    try std.testing.expect(model.shown == null);
    try std.testing.expectEqual(@as(?i32, null), model.msUntilHide(first + 1900));
    try std.testing.expect(!model.expire(first + 2000));
}

test "muting counts as a change" {
    var model = Model{};
    model.connect(.volume, test_start_ms);
    _ = model.observe(.{ .kind = .volume, .percent = 30 }, test_start_ms);
    try std.testing.expect(model.observe(.{ .kind = .volume, .percent = 30, .muted = true }, test_start_ms + 3000));
}

test "reconnecting a source starts a new baseline" {
    var model = Model{};
    model.connect(.brightness, test_start_ms);
    _ = model.observe(brightnessOf(50), test_start_ms);
    model.connect(.brightness, test_start_ms + 5000);
    try std.testing.expect(!model.observe(brightnessOf(80), test_start_ms + 8000));
    try std.testing.expect(model.observe(brightnessOf(20), test_start_ms + 9000));
}

test "disconnecting hides that source's panel" {
    var model = Model{};
    model.connect(.brightness, test_start_ms);
    _ = model.observe(brightnessOf(50), test_start_ms);
    _ = model.observe(brightnessOf(60), test_start_ms + 2000);
    model.disconnect(.volume);
    try std.testing.expect(model.shown != null);
    model.disconnect(.brightness);
    try std.testing.expect(model.shown == null);
}
