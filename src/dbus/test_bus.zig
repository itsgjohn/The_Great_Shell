// SPDX-License-Identifier: GPL-3.0-or-later
//! A private `dbus-daemon` for tests, so they never touch the real session
//! bus. Tests skip when the `dbus-daemon` binary is not installed.

const std = @import("std");
const Bus = @import("bus.zig").Bus;

/// Longest bus address line we expect `dbus-daemon` to print.
const address_buffer_size = 512;
/// Most connections `pumpUntil` polls at once.
const max_pumped_buses = 4;
/// How long `pumpUntil` waits for the condition before failing the test.
const pump_timeout_ms = 2000;
/// One poll wait inside `pumpUntil`; short so the overall deadline is kept.
const pump_step_ms = 50;

/// A running private bus daemon and the address clients connect to.
pub const TestBus = struct {
    child: std.process.Child,
    address_buffer: [address_buffer_size]u8,
    address_len: usize,

    /// Starts the daemon and waits until it prints its address. Fails with
    /// `error.SkipZigTest` when `dbus-daemon` is missing. Call `stop` after.
    pub fn start(self: *TestBus, io: std.Io) !void {
        self.child = std.process.spawn(io, .{
            .argv = &.{ "dbus-daemon", "--session", "--nofork", "--print-address=1" },
            .stdin = .ignore,
            .stdout = .pipe,
            .stderr = .ignore,
        }) catch |err| switch (err) {
            error.FileNotFound => return error.SkipZigTest,
            else => return err,
        };
        errdefer self.stop(io);
        try self.readAddress(io);
    }

    /// The bus address, ready to pass to `Bus.openAddress`.
    pub fn address(self: *const TestBus) [:0]const u8 {
        return self.address_buffer[0..self.address_len :0];
    }

    /// Kills the daemon and waits for it to exit.
    pub fn stop(self: *TestBus, io: std.Io) void {
        // SIGKILL, because the daemon inherits the test runner's blocked
        // signals and ignores the SIGTERM that `Child.kill` sends.
        std.posix.kill(self.child.id.?, .KILL) catch {};
        _ = self.child.wait(io) catch {};
    }

    // The daemon prints its address once it accepts connections, so reading
    // that line is also the readiness wait.
    fn readAddress(self: *TestBus, io: std.Io) !void {
        var read_buffer: [address_buffer_size]u8 = undefined;
        var reader = self.child.stdout.?.readerStreaming(io, &read_buffer);
        const line = try reader.interface.takeDelimiterExclusive('\n');
        if (line.len >= self.address_buffer.len) return error.AddressTooLong;
        @memcpy(self.address_buffer[0..line.len], line);
        self.address_buffer[line.len] = 0;
        self.address_len = line.len;
    }
};

/// Processes `buses` until `done` turns true, for tests where one connection
/// answers another in the same thread. Fails with `error.Timeout` after
/// `pump_timeout_ms`.
pub fn pumpUntil(buses: []const Bus, done: *const bool) !void {
    return pumpUntilCheck(buses, @constCast(done), readFlag);
}

// The monotonic clock in milliseconds. A copy of `anim/monotonic.zig`,
// because the D-Bus module is built on its own and cannot import it.
fn monotonicNowMs() i64 {
    var now: std.os.linux.timespec = undefined;
    // Cannot fail for the monotonic clock with a valid pointer.
    _ = std.os.linux.clock_gettime(.MONOTONIC, &now);
    return now.sec * std.time.ms_per_s + @divTrunc(now.nsec, std.time.ns_per_ms);
}

fn readFlag(context: ?*anyopaque) bool {
    const flag: *const bool = @ptrCast(@alignCast(context.?));
    return flag.*;
}

/// Like `pumpUntil`, but stops when `condition(context)` returns true, for
/// waiting on state a handler changes rather than on a single flag.
pub fn pumpUntilCheck(buses: []const Bus, context: ?*anyopaque, condition: *const fn (context: ?*anyopaque) bool) !void {
    std.debug.assert(buses.len <= max_pumped_buses);
    var poll_fds: [max_pumped_buses]std.posix.pollfd = undefined;
    // A real deadline, not a count of poll steps: poll returns early whenever
    // a message arrives, so counting steps would give up too soon on a busy
    // bus or a loaded machine.
    const deadline_ms = monotonicNowMs() + pump_timeout_ms;
    while (!condition(context)) {
        if (monotonicNowMs() >= deadline_ms) return error.Timeout;
        for (buses, 0..) |bus, index| {
            try bus.process();
            poll_fds[index] = .{ .fd = try bus.fd(), .events = try bus.events(), .revents = 0 };
        }
        if (condition(context)) return;
        _ = try std.posix.poll(poll_fds[0..buses.len], pump_step_ms);
    }
}
