// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the lock screen into the loop: it follows `[lock]`, answers the
//! `lock` command, takes the keys the lock surfaces deliver, runs the PAM
//! check in a child (its result pipe is this source's poll slot, with the
//! check's timeout), and hands the panel what to show. The screen is only
//! unlocked after PAM accepted the password; turning `[lock]` off while
//! locked does not unlock.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const poll_slot = @import("poll_slot.zig");
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const monotonic = @import("../anim/monotonic.zig");
const lock_state = @import("../lock/lock_state.zig");
const lock_panel = @import("../lock/lock_panel.zig");
const AuthCheck = @import("../lock/auth_check.zig").AuthCheck;
const AuthTarget = @import("../lock/auth_target.zig").AuthTarget;
const AuthResult = @import("../lock/auth_protocol.zig").AuthResult;
const ClockTimer = @import("../clock/clock_timer.zig").ClockTimer;
const power_actions = @import("../power/power_actions.zig");

const ok_reply = "ok\n";
const disabled_reply = "disabled\n";
const already_locked_reply = "already locked\n";
const cannot_lock_reply = "err cannot lock the screen (see the shell's log)\n";

/// The lock screen as a loop source (see `sources.zig`).
pub const LockSource = struct {
    /// The running PAM check's result pipe, and the minute timer that keeps
    /// the time on the screen current.
    pub const slot_count = 2;
    const check_slot = 0;
    const clock_slot = 1;

    settings: schema.Lock = .{},
    animation: schema.Animation = .{},
    /// Ticks on every whole minute while locked; null otherwise.
    clock: ?ClockTimer = null,
    state: lock_state.State = .{},
    /// The running password check, if any.
    check: ?AuthCheck = null,
    /// Whose password is checked; worked out when the lock starts.
    target: ?AuthTarget = null,
    /// Suspend as soon as the compositor confirms the lock (the power menu's
    /// Suspend with `lock_before_suspend`).
    suspend_once_locked: bool = false,

    /// Follows the `[lock]` settings. Never unlocks.
    pub fn sync(self: *LockSource, config: *const schema.Config) void {
        self.settings = config.lock;
        self.animation = config.animation;
    }

    /// Stops a running check, for shutdown. The screen stays as it is.
    pub fn close(self: *LockSource) void {
        if (self.check) |check| check.cancel();
        self.check = null;
        self.closeClock();
    }

    fn closeClock(self: *LockSource) void {
        if (self.clock) |*timer| timer.close();
        self.clock = null;
    }

    // Opens the minute timer for a new lock. Without it the time on the
    // screen goes stale, which is not worth failing the lock for.
    fn openClock(self: *LockSource) void {
        self.closeClock();
        self.clock = ClockTimer.open(false) catch |err| {
            std.log.warn("lock: cannot start the clock timer: {s}", .{@errorName(err)});
            return;
        };
    }

    /// Polls the check's result pipe until its deadline, or wakes when a
    /// failure delay ends so the "wait" line can go.
    pub fn setPollFds(self: *LockSource, slots: *[slot_count]posix.pollfd) i32 {
        slots.* = @splat(poll_slot.empty);
        if (!self.state.isActive()) self.closeClock();
        if (self.clock) |timer| slots[clock_slot].fd = timer.fd();
        const now = monotonic.nowMs();
        if (self.check) |check| {
            slots[check_slot].fd = check.result_fd;
            return check.timeLeftMs(now);
        }
        if (self.state.status != .waiting) return poll_slot.wait_forever;
        const left = self.state.delay.waitLeftMs(now) orelse return 0;
        return @intCast(left);
    }

    /// Takes the check's verdict, gives up a check past its deadline, and
    /// clears the "wait" line. True when the panel must be shown again.
    pub fn process(self: *LockSource, slots: *const [slot_count]posix.pollfd) bool {
        const minute_passed = self.acknowledgeClock(slots[clock_slot]);
        return self.processCheck(slots[check_slot]) or minute_passed;
    }

    // True when the minute timer fired; the time must be drawn again.
    fn acknowledgeClock(self: *LockSource, slot: posix.pollfd) bool {
        const timer = if (self.clock) |*open_timer| open_timer else return false;
        if (slot.revents == 0) return false;
        _ = timer.acknowledge() catch |err| {
            std.log.warn("lock: the clock timer failed, the time stops: {s}", .{@errorName(err)});
            self.closeClock();
        };
        return true;
    }

    fn processCheck(self: *LockSource, slot: posix.pollfd) bool {
        const now = monotonic.nowMs();
        const check = self.check orelse return self.state.delayPassed(now);
        if (slot.revents != 0) {
            self.check = null;
            return self.takeResult(check.finish(), now);
        }
        if (check.timeLeftMs(now) > 0) return false;
        check.cancel();
        self.check = null;
        std.log.warn("lock: password check timed out", .{});
        return self.takeResult(.failed, now);
    }

    fn takeResult(self: *LockSource, result: AuthResult, now: i64) bool {
        switch (result) {
            .accepted => {},
            .rejected => std.log.info("lock: auth failed", .{}),
            .failed => std.log.warn("lock: auth failed (the check broke)", .{}),
        }
        _ = self.state.checkFinished(result, now);
        return true;
    }

    /// Hands the panel what the lock screen shows; nothing once unlocked,
    /// which ends the lock.
    pub fn show(self: *const LockSource, bars: *BarSet) void {
        if (!self.state.isActive() and !bars.overlays.lock.isActive()) return;
        bars.overlays.lock.show(self.view());
    }

    fn view(self: *const LockSource) ?lock_panel.View {
        if (!self.state.isActive()) return null;
        return .{
            .dot_count = self.state.field.characterCount(),
            .status = self.state.status,
            .caps_lock = self.state.caps_lock,
            .user = if (self.target) |*target| target.request().user else "",
        };
    }

    /// Runs `lock` and returns the reply line. The surfaces that take the
    /// keyboard must already be hidden.
    pub fn lock(self: *LockSource, bars: *BarSet) []const u8 {
        if (!self.settings.enabled) return disabled_reply;
        if (self.state.isActive()) return already_locked_reply;
        // Without a user to check, nobody could unlock again.
        self.target = AuthTarget.fromSettings(&self.settings) catch |err| {
            std.log.err("lock: cannot check passwords: {s}", .{@errorName(err)});
            return cannot_lock_reply;
        };
        bars.overlays.lock.begin(bars.allocator, bars.connection, bars.library, self.animation) catch |err| {
            std.log.err("lock: cannot lock: {s}", .{@errorName(err)});
            return cannot_lock_reply;
        };
        self.state.beginLock();
        self.openClock();
        self.show(bars);
        return ok_reply;
    }

    /// True while the screen is locked or about to be.
    pub fn isActive(self: *const LockSource) bool {
        return self.state.isActive();
    }

    /// Suspends now when already locked, else as soon as the lock holds.
    pub fn suspendWhenLocked(self: *LockSource) void {
        if (self.state.phase == .locked) return power_actions.suspendSession();
        self.suspend_once_locked = true;
    }

    /// The compositor answered the lock request (or ended the lock).
    pub fn compositorSaid(self: *LockSource, event: lock_panel.LockEvent, bars: *BarSet) void {
        switch (event) {
            .locked => {
                self.state.lockConfirmed();
                std.log.info("lock: locked", .{});
            },
            .finished => {
                if (self.state.phase == .locked) {
                    std.log.warn("lock: ended by compositor", .{});
                } else {
                    std.log.warn("lock: denied by compositor", .{});
                }
                self.close();
                self.state.end();
            },
        }
        // A refused lock still suspends: that was asked for too.
        if (self.suspend_once_locked) power_actions.suspendSession();
        self.suspend_once_locked = false;
        self.show(bars);
    }

    /// Handles one keyboard event. True when the panel must be shown again.
    pub fn handleKey(self: *LockSource, event: KeyEvent) bool {
        const key = switch (event) {
            .key => |key| key,
            .enter, .leave => return false,
        };
        if (key.state == .released) return false;
        if (key.state == .repeated and isEnter(key.symbol)) return false;
        const now = monotonic.nowMs();
        const input = lock_state.KeyInput{
            .symbol = key.symbol,
            .text = key.text.slice(),
            .ctrl = key.modifiers.ctrl,
            .alt = key.modifiers.alt,
            .caps_lock = key.modifiers.caps_lock,
        };
        return switch (self.state.handleKey(input, now)) {
            .none => false,
            .redraw, .unlock => true,
            .submit => self.startCheck(now),
        };
    }

    fn startCheck(self: *LockSource, now: i64) bool {
        const target = if (self.target) |*known| known else return self.takeResult(.failed, now);
        self.check = AuthCheck.start(target.request(), self.state.field.slice(), now) catch |err| {
            std.log.warn("lock: cannot start the password check: {s}", .{@errorName(err)});
            return self.takeResult(.failed, now);
        };
        return true;
    }
};

fn isEnter(symbol: u32) bool {
    return symbol == lock_state.symbols.return_key or symbol == lock_state.symbols.keypad_enter;
}

test "lock replies disabled while [lock] is off and keys do nothing" {
    var source = LockSource{};
    defer source.close();
    source.sync(&schema.Config{});
    var bars: BarSet = undefined;
    try std.testing.expectEqualStrings(disabled_reply, source.lock(&bars));
    try std.testing.expect(!source.isActive());
    try std.testing.expect(!source.handleKey(.{ .key = .{ .symbol = 'a', .text = .{}, .modifiers = .{}, .state = .pressed } }));
}

test "turning [lock] off while locked keeps the lock" {
    var source = LockSource{};
    source.state.beginLock();
    source.state.lockConfirmed();
    source.sync(&schema.Config{});
    try std.testing.expect(source.isActive());
    var bars: BarSet = undefined;
    var config = schema.Config{};
    config.lock.enabled = true;
    source.sync(&config);
    try std.testing.expectEqualStrings(already_locked_reply, source.lock(&bars));
}

test "with no check running the source waits forever" {
    var source = LockSource{};
    var slots: [LockSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    try std.testing.expectEqual(poll_slot.unused_fd, slots[0].fd);
    try std.testing.expectEqual(poll_slot.unused_fd, slots[1].fd);
}
