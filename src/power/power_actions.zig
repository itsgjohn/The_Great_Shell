// SPDX-License-Identifier: GPL-3.0-or-later
//! What the power menu's buttons do. Suspend, restart and shut down are
//! calls to logind on the system bus (`org.freedesktop.login1.Manager`), which
//! is opened only for the moment of the call. Lock and log out run a command
//! from `[power]` when one is set; otherwise log out asks Mango to quit
//! (`dispatch quit`) and lock only logs. With `[lock]` on, Lock (and Suspend
//! with `lock_before_suspend`) go to the shell's own lock screen instead; see
//! `lockRequestFor`. This is the only power file that touches the bus or a
//! process.

const std = @import("std");
const schema = @import("../config/schema.zig");
const Bus = @import("../dbus/bus.zig").Bus;
const mango_socket = @import("../mango/mango_socket.zig");
const exec_line = @import("../launcher/exec_line.zig");
const spawner = @import("../launcher/spawner.zig");
const power_state = @import("power_state.zig");

const Action = power_state.Action;

const logind_name = "org.freedesktop.login1";
const manager_path = "/org/freedesktop/login1";
const manager_interface = "org.freedesktop.login1.Manager";
/// `Suspend`, `Reboot` and `PowerOff` take "interactive": true lets logind
/// ask the user for authorisation when policy needs it.
const interactive = true;
const mango_quit_command = "quit";

/// What the power menu asks of the shell's own lock screen.
pub const LockRequest = enum {
    lock,
    /// Lock, and suspend once the lock holds.
    lock_then_suspend,
};

/// The lock screen's part in `action`, or null when the action runs here.
pub fn lockRequestFor(action: Action, lock_settings: *const schema.Lock) ?LockRequest {
    if (!lock_settings.enabled) return null;
    return switch (action) {
        .lock => .lock,
        .suspend_session => if (lock_settings.lock_before_suspend) .lock_then_suspend else null,
        else => null,
    };
}

/// Asks logind to suspend; a failure is logged here.
pub fn suspendSession() void {
    callLogind("Suspend");
}

/// What the actions learnt from the shell's environment at start.
pub const Environment = struct {
    /// Mango's socket, null when Mango did not say.
    mango_path: ?[]const u8 = null,
    /// Where commands run.
    home: ?[]const u8 = null,
};

/// True when logind's answer to a `Can...` call lets the action run:
/// "yes", or "challenge" (allowed after authorisation).
pub fn answerAllows(answer: []const u8) bool {
    return std.mem.eql(u8, answer, "yes") or std.mem.eql(u8, answer, "challenge");
}

/// Asks logind which of suspend, restart and shut down the system allows.
/// Lock and log out are always allowed. When logind cannot be reached, one
/// warning is logged and every button stays usable, so a missing logind does
/// not hide the menu.
pub fn queryAvailability() power_state.Availability {
    var availability = power_state.Availability{};
    const bus = Bus.openSystem() catch |err| {
        std.log.warn("power: system bus unavailable ({s}), not checking what is allowed", .{@errorName(err)});
        return availability;
    };
    defer bus.close();
    const questions = [_]struct { action: Action, member: [:0]const u8 }{
        .{ .action = .suspend_session, .member = "CanSuspend" },
        .{ .action = .restart, .member = "CanReboot" },
        .{ .action = .shutdown, .member = "CanPowerOff" },
    };
    for (questions) |question| {
        const answer = askLogind(bus, question.member) catch |err| {
            std.log.warn("power: {s} failed ({s})", .{ question.member, @errorName(err) });
            continue;
        };
        availability.allowed[@backingInt(question.action)] = answerAllows(answer.slice());
    }
    return availability;
}

/// Logind's one-word answer, copied out of the reply message.
const Answer = struct {
    bytes: [16]u8 = undefined,
    len: usize = 0,

    fn slice(self: *const Answer) []const u8 {
        return self.bytes[0..self.len];
    }
};

fn askLogind(bus: Bus, member: [:0]const u8) !Answer {
    const call = try bus.newMethodCall(logind_name, manager_path, manager_interface, member);
    defer call.unref();
    const reply = try bus.call(call);
    defer reply.unref();
    const text = try reply.readString();
    var answer = Answer{};
    answer.len = @min(text.len, answer.bytes.len);
    @memcpy(answer.bytes[0..answer.len], text[0..answer.len]);
    return answer;
}

/// Does `action`. Failures are logged here, once, and otherwise ignored: the
/// menu has already closed, so there is nobody to tell.
pub fn perform(
    io: std.Io,
    allocator: std.mem.Allocator,
    action: Action,
    settings: *const schema.Power,
    environment: Environment,
) void {
    switch (action) {
        .lock => lock(allocator, settings, environment),
        .logout => logout(io, allocator, settings, environment),
        .suspend_session => callLogind("Suspend"),
        .restart => callLogind("Reboot"),
        .shutdown => callLogind("PowerOff"),
    }
}

fn lock(allocator: std.mem.Allocator, settings: *const schema.Power, environment: Environment) void {
    const command = settings.lock_command.slice();
    if (command.len == 0) {
        std.log.info("power: lock (no lock_command, and [lock] is off)", .{});
        return;
    }
    runCommand(allocator, command, environment);
}

fn logout(io: std.Io, allocator: std.mem.Allocator, settings: *const schema.Power, environment: Environment) void {
    const command = settings.logout_command.slice();
    if (command.len > 0) return runCommand(allocator, command, environment);
    const path = environment.mango_path orelse {
        std.log.warn("power: cannot log out: Mango's socket is unknown and no logout_command is set", .{});
        return;
    };
    mango_socket.dispatch(io, allocator, path, mango_quit_command) catch |err| {
        std.log.warn("power: cannot ask Mango to quit: {s}", .{@errorName(err)});
    };
}

// Splits `command` by the desktop-file quoting rules (so `sh -c 'a b'`
// works) and runs it detached in the home folder.
fn runCommand(allocator: std.mem.Allocator, command: []const u8, environment: Environment) void {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arguments = exec_line.split(arena.allocator(), command) catch |err| {
        std.log.warn("power: cannot read the command \"{s}\": {s}", .{ command, @errorName(err) });
        return;
    };
    spawner.spawnDetached(allocator, arguments, environment.home) catch |err| {
        std.log.warn("power: cannot run \"{s}\": {s}", .{ command, @errorName(err) });
    };
}

fn callLogind(member: [:0]const u8) void {
    const bus = Bus.openSystem() catch |err| {
        std.log.warn("power: system bus unavailable ({s})", .{@errorName(err)});
        return;
    };
    defer bus.close();
    sendToLogind(bus, member) catch |err| {
        std.log.warn("power: {s} failed ({s})", .{ member, @errorName(err) });
    };
}

fn sendToLogind(bus: Bus, member: [:0]const u8) !void {
    const call = try bus.newMethodCall(logind_name, manager_path, manager_interface, member);
    defer call.unref();
    try call.appendBool(interactive);
    const reply = try bus.call(call);
    reply.unref();
}

test "the lock screen takes Lock, and Suspend only with lock_before_suspend" {
    var lock_settings = schema.Lock{};
    try std.testing.expectEqual(@as(?LockRequest, null), lockRequestFor(.lock, &lock_settings));
    lock_settings.enabled = true;
    try std.testing.expectEqual(@as(?LockRequest, .lock), lockRequestFor(.lock, &lock_settings));
    try std.testing.expectEqual(@as(?LockRequest, null), lockRequestFor(.suspend_session, &lock_settings));
    lock_settings.lock_before_suspend = true;
    try std.testing.expectEqual(@as(?LockRequest, .lock_then_suspend), lockRequestFor(.suspend_session, &lock_settings));
    try std.testing.expectEqual(@as(?LockRequest, null), lockRequestFor(.restart, &lock_settings));
}

test "logind's answers: yes and challenge allow, no and na do not" {
    try std.testing.expect(answerAllows("yes"));
    try std.testing.expect(answerAllows("challenge"));
    try std.testing.expect(!answerAllows("no"));
    try std.testing.expect(!answerAllows("na"));
    try std.testing.expect(!answerAllows(""));
}
