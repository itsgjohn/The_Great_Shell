// SPDX-License-Identifier: GPL-3.0-or-later
//! One password check in a child process, so a slow or hanging PAM module
//! never blocks the shell. The shell writes the password into a pipe; the
//! child runs PAM and writes one result byte into another pipe (see
//! `auth_protocol.zig`), which the shell's loop polls. A check that takes
//! longer than `timeout_ms` is killed.

const std = @import("std");
const linux = std.os.linux;
const auth_protocol = @import("auth_protocol.zig");
const pam_auth = @import("pam_auth.zig");
const password_field = @import("../password_field/password_field.zig");

const AuthResult = auth_protocol.AuthResult;

/// Longest a check may take before it counts as broken.
pub const timeout_ms = 30_000;
/// Exit code of the child; nobody reads it, the result byte is the answer.
const child_exit_code = 0;
const read_end = 0;
const write_end = 1;

/// A running check. Exactly one of `finish` and `cancel` ends it.
pub const AuthCheck = struct {
    pid: std.c.pid_t,
    /// Becomes readable when the child answered or died.
    result_fd: linux.fd_t,
    /// Monotonic time after which the check is given up.
    deadline_ms: i64,

    /// Forks the child that checks `password` for `request` and hands it the
    /// password. `now_ms` is the monotonic time, for the deadline.
    pub fn start(request: pam_auth.Request, password: []const u8, now_ms: i64) !AuthCheck {
        const password_pipe = try openPipe();
        const result_pipe = openPipe() catch |err| {
            closeBoth(password_pipe);
            return err;
        };
        const pid = std.c.fork();
        if (pid < 0) {
            closeBoth(password_pipe);
            closeBoth(result_pipe);
            return error.ForkFailed;
        }
        if (pid == 0) {
            // The child's copies of the shell's ends must go, or the
            // password pipe never reaches its end.
            _ = linux.close(password_pipe[write_end]);
            _ = linux.close(result_pipe[read_end]);
            runChild(password_pipe[read_end], result_pipe[write_end], request);
        }

        _ = linux.close(password_pipe[read_end]);
        _ = linux.close(result_pipe[write_end]);
        // The password is far smaller than a pipe's buffer, so this never
        // waits for the child.
        const sent = auth_protocol.writeAll(password_pipe[write_end], password);
        _ = linux.close(password_pipe[write_end]);
        const check = AuthCheck{ .pid = pid, .result_fd = result_pipe[read_end], .deadline_ms = now_ms + timeout_ms };
        sent catch {
            check.cancel();
            return error.PasswordNotSent;
        };
        return check;
    }

    /// Milliseconds left before the deadline, at least 0, for `poll`.
    pub fn timeLeftMs(self: *const AuthCheck, now_ms: i64) i32 {
        const left = @max(self.deadline_ms - now_ms, 0);
        return @intCast(@min(left, timeout_ms));
    }

    /// Reads the answer once `result_fd` is readable, and reaps the child.
    pub fn finish(self: AuthCheck) AuthResult {
        var byte: [1]u8 = undefined;
        const count = auth_protocol.readSome(self.result_fd, &byte) catch 0;
        _ = linux.close(self.result_fd);
        // The child exits right after answering, so this wait is short.
        var status: c_int = 0;
        _ = std.c.waitpid(self.pid, &status, 0);
        return auth_protocol.decode(count, byte[0]);
    }

    /// Kills the child and frees what the check holds, for a timeout or
    /// shutdown.
    pub fn cancel(self: AuthCheck) void {
        _ = std.c.kill(self.pid, .KILL);
        var status: c_int = 0;
        _ = std.c.waitpid(self.pid, &status, 0);
        _ = linux.close(self.result_fd);
    }
};

fn openPipe() ![2]linux.fd_t {
    var fds: [2]linux.fd_t = undefined;
    // Close-on-exec, so programs that PAM modules start do not inherit them.
    if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return error.PipeFailed;
    return fds;
}

fn closeBoth(fds: [2]linux.fd_t) void {
    _ = linux.close(fds[read_end]);
    _ = linux.close(fds[write_end]);
}

/// Runs in the child: reads the password, asks PAM, answers, exits. It never
/// returns into the shell's code.
fn runChild(password_fd: linux.fd_t, result_fd: linux.fd_t, request: pam_auth.Request) noreturn {
    var password: [password_field.capacity]u8 = undefined;
    const result = if (auth_protocol.readAll(password_fd, &password)) |typed|
        pam_auth.authenticate(request, typed)
    else |_|
        AuthResult.failed;
    std.crypto.secureZero(u8, &password);
    // Nothing more can be done if this fails: the shell then reads no byte,
    // which counts as a broken check.
    auth_protocol.writeAll(result_fd, &.{auth_protocol.encode(result)}) catch {};
    std.c._exit(child_exit_code);
}

const testing = std.testing;

// A private PAM service file in a temporary folder, so the tests never touch
// the system's PAM setup or a real password.
fn checkWithService(service_text: []const u8, password: []const u8) !AuthResult {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "test-service", .data = service_text });
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const relative = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const absolute = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, relative, testing.allocator);
    defer testing.allocator.free(absolute);
    const directory = try testing.allocator.dupeSentinel(u8, absolute, 0);
    defer testing.allocator.free(directory);

    const request = pam_auth.Request{ .service = "test-service", .user = "root", .config_dir = directory };
    const check = try AuthCheck.start(request, password, 0);
    var poll_fds = [_]std.posix.pollfd{.{ .fd = check.result_fd, .events = std.posix.POLL.IN, .revents = 0 }};
    _ = try std.posix.poll(&poll_fds, timeout_ms);
    return check.finish();
}

test "a service that permits accepts, one that denies rejects" {
    const permit = "auth required pam_permit.so\naccount required pam_permit.so\n";
    const deny = "auth required pam_deny.so\naccount required pam_permit.so\n";
    try testing.expectEqual(AuthResult.accepted, try checkWithService(permit, "anything"));
    try testing.expectEqual(AuthResult.rejected, try checkWithService(deny, "anything"));
}

test "the time left never goes below zero" {
    const check = AuthCheck{ .pid = 0, .result_fd = -1, .deadline_ms = 1000 };
    try testing.expectEqual(@as(i32, 400), check.timeLeftMs(600));
    try testing.expectEqual(@as(i32, 0), check.timeLeftMs(5000));
}
