// SPDX-License-Identifier: GPL-3.0-or-later
//! Runs a program in a child process and collects what it prints, without
//! ever blocking the loop: the loop polls `output_fd`, calls `readReady` when
//! it is readable and `cancel` when `timeLeftMs` has run out. The wallpaper
//! uses it for `matugen`, which may take a second on a big picture. The only
//! wallpaper file that calls fork and exec.

const std = @import("std");
const linux = std.os.linux;

// execvp searches PATH for us; the standard library only wraps execve.
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;

/// Longest the child may run before it is killed.
pub const timeout_ms = 20_000;
/// Most output kept; matugen's JSON is about 8 KiB.
pub const max_output_bytes = 64 * 1024;
/// Exit code of a child whose program could not be started (as a shell does).
const exec_failed_code = 127;
const read_end = 0;
const write_end = 1;
const stdout_fd = 1;
const stderr_fd = 2;

/// What `readReady` found.
pub const Progress = enum { more, finished, too_long };

/// How the child ended.
pub const Outcome = enum { succeeded, failed };

/// A running child. Exactly one of `finish` and `cancel` ends it.
pub const Child = struct {
    pid: std.c.pid_t,
    /// Becomes readable when there is output or the child closed its end.
    output_fd: linux.fd_t,
    /// Monotonic time after which the child is given up.
    deadline_ms: i64,
    output: [max_output_bytes]u8 = undefined,
    output_length: usize = 0,

    /// Starts `argv` (program first, looked up in `PATH`) with its standard
    /// output on a pipe and its standard error on `/dev/null`. `allocator`
    /// only builds the argument list, before the fork. A missing program is
    /// not an error here: the child exits with 127, which `finish` reports.
    pub fn start(allocator: std.mem.Allocator, arguments: []const []const u8, now_ms: i64) !Child {
        if (arguments.len == 0) return error.EmptyCommand;
        var arena = std.heap.ArenaAllocator.init(allocator);
        defer arena.deinit();
        const argv = try nullTerminated(arena.allocator(), arguments);

        var fds: [2]linux.fd_t = undefined;
        // Close-on-exec, so only the child's own stdout copy survives exec.
        if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return error.PipeFailed;
        const pid = std.c.fork();
        if (pid < 0) {
            _ = linux.close(fds[read_end]);
            _ = linux.close(fds[write_end]);
            return error.ForkFailed;
        }
        if (pid == 0) runChild(fds[write_end], argv);
        _ = linux.close(fds[write_end]);
        return .{ .pid = pid, .output_fd = fds[read_end], .deadline_ms = now_ms + timeout_ms };
    }

    /// Milliseconds left before the deadline, at least 0, for `poll`.
    pub fn timeLeftMs(self: *const Child, now_ms: i64) i32 {
        const left = @max(self.deadline_ms - now_ms, 0);
        return @intCast(@min(left, timeout_ms));
    }

    /// Reads what is waiting. `finished` means the child closed its output.
    pub fn readReady(self: *Child) Progress {
        const room = self.output[self.output_length..];
        if (room.len == 0) return .too_long;
        const count = std.posix.read(self.output_fd, room) catch return .finished;
        if (count == 0) return .finished;
        self.output_length += count;
        return .more;
    }

    /// What the child printed so far.
    pub fn printed(self: *const Child) []const u8 {
        return self.output[0..self.output_length];
    }

    /// Reaps the child once its output ended and says how it exited.
    pub fn finish(self: *const Child) Outcome {
        _ = linux.close(self.output_fd);
        var status: c_int = 0;
        // The output only ends when the child exits, so this wait is short.
        _ = std.c.waitpid(self.pid, &status, 0);
        return if (exitedCleanly(status)) .succeeded else .failed;
    }

    /// Kills the child and frees what it holds, for a timeout or shutdown.
    pub fn cancel(self: *const Child) void {
        _ = std.c.kill(self.pid, .KILL);
        var status: c_int = 0;
        _ = std.c.waitpid(self.pid, &status, 0);
        _ = linux.close(self.output_fd);
    }
};

// A signal death (for example a crash) is a failure like a non-zero exit.
fn exitedCleanly(status: c_int) bool {
    const raw: u32 = @intCast(status);
    return linux.W.IFEXITED(raw) and linux.W.EXITSTATUS(raw) == 0;
}

fn nullTerminated(allocator: std.mem.Allocator, arguments: []const []const u8) std.mem.Allocator.Error![:null]?[*:0]const u8 {
    const argv = try allocator.allocSentinel(?[*:0]const u8, arguments.len, null);
    for (arguments, 0..) |argument, index| argv[index] = (try allocator.dupeSentinel(u8, argument, 0)).ptr;
    return argv;
}

// Runs in the child: only async-signal-safe calls, no allocation.
fn runChild(write_fd: linux.fd_t, argv: [:null]const ?[*:0]const u8) noreturn {
    _ = std.c.dup2(write_fd, stdout_fd);
    const null_fd = std.c.open("/dev/null", .{ .ACCMODE = .RDWR });
    if (null_fd >= 0) _ = std.c.dup2(null_fd, stderr_fd);
    _ = execvp(argv[0].?, argv.ptr);
    std.c._exit(exec_failed_code);
}

fn waitReadable(child: *const Child) void {
    var slots = [_]std.posix.pollfd{.{ .fd = child.output_fd, .events = std.posix.POLL.IN, .revents = 0 }};
    _ = std.posix.poll(&slots, timeout_ms) catch {};
}

test "a child's output is collected and its clean exit reported" {
    var child = try Child.start(std.testing.allocator, &.{ "/bin/sh", "-c", "printf hello" }, 0);
    while (true) {
        waitReadable(&child);
        if (child.readReady() != .more) break;
    }
    try std.testing.expectEqualStrings("hello", child.printed());
    try std.testing.expectEqual(Outcome.succeeded, child.finish());
}

test "a missing program and a failing one both count as failed" {
    var missing = try Child.start(std.testing.allocator, &.{"/work/no-such-program"}, 0);
    waitReadable(&missing);
    try std.testing.expectEqual(Progress.finished, missing.readReady());
    try std.testing.expectEqual(Outcome.failed, missing.finish());

    var failing = try Child.start(std.testing.allocator, &.{ "/bin/sh", "-c", "exit 3" }, 0);
    waitReadable(&failing);
    try std.testing.expectEqual(Progress.finished, failing.readReady());
    try std.testing.expectEqual(Outcome.failed, failing.finish());
}

test "a child past its deadline can be cancelled" {
    const child = try Child.start(std.testing.allocator, &.{ "/bin/sh", "-c", "sleep 30" }, 0);
    try std.testing.expectEqual(@as(i32, 0), child.timeLeftMs(timeout_ms * 2));
    child.cancel();
}
