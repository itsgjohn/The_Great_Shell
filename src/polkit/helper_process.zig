// SPDX-License-Identifier: GPL-3.0-or-later
//! Opens one conversation with polkit's privileged helper, which runs PAM
//! for the agent and tells polkitd the result itself. polkit 126 and newer
//! run the helper from a systemd socket (`/run/polkit/agent-helper.socket`):
//! connecting starts a privileged helper on that connection, which first
//! reads the user name and the cookie as two lines. Older installs have a
//! setuid binary instead, run here over two pipes: setuid, it takes the user
//! as its argument and reads only the cookie; without setuid it takes
//! `--socket-activated` and reads both lines (that is also what the checks'
//! fake helper gets). Either way the rest is the line protocol in
//! `helper_protocol.zig`.

const std = @import("std");
const linux = std.os.linux;

// The standard library only wraps execve; the helper needs no environment
// beyond ours.
extern "c" fn execv(path: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;

/// Exit code of the child when the helper cannot be started (as a shell).
const exec_failed_code = 127;
/// Longest path the helper or its socket may have.
pub const path_capacity = 256;
/// Room for "<user>\n<cookie>\n"; polkit cookies are short.
const greeting_capacity = 512;
/// Room for `sockaddr_un.path`.
const socket_path_capacity = 108;
const read_end = 0;
const write_end = 1;

/// Where the helper lives; both come from `[polkit]`.
pub const Location = struct {
    /// The setuid (or plain, for tests) helper binary.
    binary: []const u8,
    /// The systemd socket; used instead of the binary when it exists.
    socket: []const u8,
};

/// A running helper. `close` ends it.
pub const HelperProcess = struct {
    /// What we write answers to.
    write_fd: linux.fd_t,
    /// What the helper's lines arrive on; the same fd for a socket.
    read_fd: linux.fd_t,
    /// The child to reap; null for a socket connection.
    pid: ?std.c.pid_t,

    /// Starts a helper for `user` and `cookie` at `location` and sends it
    /// what it reads first. The read side is non-blocking.
    pub fn open(location: Location, user: []const u8, cookie: []const u8) !HelperProcess {
        if (exists(location.socket)) {
            if (connectSocket(location.socket)) |fd| {
                var helper = HelperProcess{ .write_fd = fd, .read_fd = fd, .pid = null };
                errdefer helper.close();
                try helper.sendGreeting(user, cookie, true);
                return helper;
            } else |_| {
                // A socket nobody answers on is no better than none.
            }
        }
        const setuid = isSetuid(location.binary);
        var helper = try spawn(location.binary, user, setuid);
        errdefer helper.close();
        try helper.sendGreeting(user, cookie, !setuid);
        return helper;
    }

    /// Writes all of `bytes` to the helper. Answers are tiny next to a
    /// pipe's buffer, so this does not wait on the helper.
    pub fn write(self: *const HelperProcess, bytes: []const u8) !void {
        var written: usize = 0;
        while (written < bytes.len) {
            const result = linux.write(self.write_fd, bytes[written..].ptr, bytes.len - written);
            switch (linux.errno(result)) {
                .SUCCESS => written += result,
                .INTR => continue,
                else => return error.WriteFailed,
            }
        }
    }

    /// Reads what the helper wrote into `buffer`: the byte count, 0 at its
    /// end, or `error.WouldBlock` when nothing is there yet.
    pub fn read(self: *const HelperProcess, buffer: []u8) !usize {
        while (true) {
            const result = linux.read(self.read_fd, buffer.ptr, buffer.len);
            switch (linux.errno(result)) {
                .SUCCESS => return result,
                .INTR => continue,
                .AGAIN => return error.WouldBlock,
                else => return error.ReadFailed,
            }
        }
    }

    /// Ends the conversation: closes the fds and stops and reaps the child.
    pub fn close(self: *HelperProcess) void {
        _ = linux.close(self.read_fd);
        if (self.write_fd != self.read_fd) _ = linux.close(self.write_fd);
        const pid = self.pid orelse return;
        // The helper may still wait on PAM; it has nothing left to say.
        _ = std.c.kill(pid, .KILL);
        var status: c_int = 0;
        _ = std.c.waitpid(pid, &status, 0);
        self.pid = null;
    }

    fn sendGreeting(self: *const HelperProcess, user: []const u8, cookie: []const u8, with_user: bool) !void {
        var buffer: [greeting_capacity]u8 = undefined;
        const text = if (with_user)
            try std.fmt.bufPrint(&buffer, "{s}\n{s}\n", .{ user, cookie })
        else
            try std.fmt.bufPrint(&buffer, "{s}\n", .{cookie});
        try self.write(text);
    }
};

/// True when the socket or the binary of `location` exists, so a
/// conversation can be tried at all.
pub fn isAvailable(location: Location) bool {
    return exists(location.socket) or exists(location.binary);
}

fn exists(path: []const u8) bool {
    var buffer: [path_capacity]u8 = undefined;
    const path_z = std.fmt.bufPrintSentinel(&buffer, "{s}", .{path}, 0) catch return false;
    return std.c.access(path_z.ptr, std.c.F_OK) == 0;
}

fn isSetuid(path: []const u8) bool {
    var buffer: [path_capacity]u8 = undefined;
    const path_z = std.fmt.bufPrintSentinel(&buffer, "{s}", .{path}, 0) catch return false;
    var status: linux.Statx = undefined;
    if (linux.errno(linux.statx(linux.AT.FDCWD, path_z.ptr, 0, .{ .MODE = true }, &status)) != .SUCCESS) return false;
    return status.mode & linux.S.ISUID != 0;
}

fn connectSocket(path: []const u8) !linux.fd_t {
    if (path.len >= socket_path_capacity) return error.PathTooLong;
    const socket_result = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
    if (linux.errno(socket_result) != .SUCCESS) return error.SocketFailed;
    const fd: linux.fd_t = @intCast(socket_result);
    errdefer _ = linux.close(fd);
    var address = linux.sockaddr.un{ .path = @splat(0) };
    @memcpy(address.path[0..path.len], path);
    if (linux.errno(linux.connect(fd, &address, @sizeOf(linux.sockaddr.un))) != .SUCCESS) return error.ConnectFailed;
    try setNonBlocking(fd);
    return fd;
}

// Forks and runs the binary with its stdin and stdout on two new pipes.
fn spawn(binary: []const u8, user: []const u8, setuid: bool) !HelperProcess {
    var binary_buffer: [path_capacity]u8 = undefined;
    const binary_z = try std.fmt.bufPrintSentinel(&binary_buffer, "{s}", .{binary}, 0);
    var user_buffer: [greeting_capacity]u8 = undefined;
    const second_z = if (setuid)
        try std.fmt.bufPrintSentinel(&user_buffer, "{s}", .{user}, 0)
    else
        try std.fmt.bufPrintSentinel(&user_buffer, "--socket-activated", .{}, 0);
    // Built before the fork: the child must not allocate.
    const argv = [_:null]?[*:0]const u8{ binary_z.ptr, second_z.ptr };

    const input = try openPipe();
    const output = openPipe() catch |err| {
        closeBoth(input);
        return err;
    };
    const pid = std.c.fork();
    if (pid < 0) {
        closeBoth(input);
        closeBoth(output);
        return error.ForkFailed;
    }
    if (pid == 0) runHelper(&argv, input[read_end], output[write_end]);

    _ = linux.close(input[read_end]);
    _ = linux.close(output[write_end]);
    var helper = HelperProcess{ .write_fd = input[write_end], .read_fd = output[read_end], .pid = pid };
    setNonBlocking(helper.read_fd) catch |err| {
        helper.close();
        return err;
    };
    return helper;
}

// Runs in the child: only async-signal-safe calls, then exec.
fn runHelper(argv: [*:null]const ?[*:0]const u8, stdin_fd: linux.fd_t, stdout_fd: linux.fd_t) noreturn {
    _ = std.c.dup2(stdin_fd, 0);
    _ = std.c.dup2(stdout_fd, 1);
    // The helper's own complaints are not ours to show.
    const null_fd = std.c.open("/dev/null", .{ .ACCMODE = .WRONLY });
    if (null_fd >= 0) _ = std.c.dup2(null_fd, 2);
    _ = execv(argv[0].?, argv);
    std.c._exit(exec_failed_code);
}

fn openPipe() ![2]linux.fd_t {
    var fds: [2]linux.fd_t = undefined;
    // Close-on-exec, so only the dup2'd copies reach the helper.
    if (linux.errno(linux.pipe2(&fds, .{ .CLOEXEC = true })) != .SUCCESS) return error.PipeFailed;
    return fds;
}

fn closeBoth(fds: [2]linux.fd_t) void {
    _ = linux.close(fds[read_end]);
    _ = linux.close(fds[write_end]);
}

fn setNonBlocking(fd: linux.fd_t) !void {
    const flags = linux.fcntl(fd, linux.F.GETFL, 0);
    if (linux.errno(flags) != .SUCCESS) return error.FcntlFailed;
    const nonblock: usize = @as(u32, @bitCast(linux.O{ .NONBLOCK = true }));
    if (linux.errno(linux.fcntl(fd, linux.F.SETFL, flags | nonblock)) != .SUCCESS) return error.FcntlFailed;
}

const testing = std.testing;
const test_script = @import("test_script.zig");
/// How long a test waits for the helper.
const test_wait_ms = 5000;

// Waits until the helper's next read returns something other than
// WouldBlock.
fn readBlocking(helper: *const HelperProcess, buffer: []u8) !usize {
    while (true) {
        var poll_fds = [_]std.posix.pollfd{.{ .fd = helper.read_fd, .events = std.posix.POLL.IN, .revents = 0 }};
        _ = try std.posix.poll(&poll_fds, test_wait_ms);
        return helper.read(buffer) catch |err| {
            if (err == error.WouldBlock) continue;
            return err;
        };
    }
}

test "a plain binary gets --socket-activated and both lines on stdin" {
    // The script prints its argument, then echoes the two lines it reads.
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const binary = try test_script.write(&tmp, "helper", "#!/bin/sh\necho \"$1\"\nhead -n 2\n");
    defer testing.allocator.free(binary);
    const no_socket = try test_script.absolutePath(&tmp, "no-socket");
    defer testing.allocator.free(no_socket);

    var helper = try HelperProcess.open(.{ .binary = binary, .socket = no_socket }, "alice", "cookie-1");
    defer helper.close();
    var collected: [128]u8 = undefined;
    var len: usize = 0;
    while (true) {
        const count = try readBlocking(&helper, collected[len..]);
        if (count == 0) break;
        len += count;
    }
    try testing.expectEqualStrings("--socket-activated\nalice\ncookie-1\n", collected[0..len]);
}
