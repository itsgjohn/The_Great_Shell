// SPDX-License-Identifier: GPL-3.0-or-later
//! Starts a program fully detached from the shell: it gets its own session,
//! no terminal, `/dev/null` for stdio, and is not our child, so it never
//! becomes a zombie and survives the shell. This is the only launcher file
//! that calls fork and exec.

const std = @import("std");
const c = std.c;

// execvp searches PATH for us; the standard library only wraps execve.
extern "c" fn execvp(file: [*:0]const u8, argv: [*:null]const ?[*:0]const u8) c_int;

/// Exit code the detached process uses when exec fails (as a shell does).
const exec_failed_code = 127;

/// Why a program could not be started.
pub const SpawnError = error{ EmptyCommand, ForkFailed } || std.mem.Allocator.Error;

/// Runs `arguments` (program first, looked up in `PATH`) detached, with
/// `working_directory` as its directory when given. Returns once the program
/// is forked, not when it has started; a missing program is not reported
/// (the detached process just exits with 127). `allocator` is only used
/// during the call: the memory must not be allocated after the fork.
pub fn spawnDetached(allocator: std.mem.Allocator, arguments: []const []const u8, working_directory: ?[]const u8) SpawnError!void {
    if (arguments.len == 0) return error.EmptyCommand;
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const argv = try nullTerminatedArguments(arena.allocator(), arguments);
    const directory: ?[:0]const u8 = if (working_directory) |path| try arena.allocator().dupeSentinel(u8, path, 0) else null;

    const first_pid = c.fork();
    if (first_pid < 0) return error.ForkFailed;
    if (first_pid == 0) becomeDetachedChild(argv, directory);
    // The first child exits at once; waiting for it is what prevents a
    // zombie. The grandchild is adopted by init.
    var status: c_int = 0;
    _ = c.waitpid(first_pid, &status, 0);
}

fn nullTerminatedArguments(allocator: std.mem.Allocator, arguments: []const []const u8) std.mem.Allocator.Error![:null]?[*:0]const u8 {
    const argv = try allocator.allocSentinel(?[*:0]const u8, arguments.len, null);
    for (arguments, 0..) |argument, index| argv[index] = (try allocator.dupeSentinel(u8, argument, 0)).ptr;
    return argv;
}

/// Runs in the first child: new session, second fork, then exit.
fn becomeDetachedChild(argv: [:null]const ?[*:0]const u8, directory: ?[:0]const u8) noreturn {
    _ = c.setsid();
    const second_pid = c.fork();
    if (second_pid != 0) c._exit(0);
    runProgram(argv, directory);
}

/// Runs in the grandchild: only async-signal-safe calls, no allocation.
fn runProgram(argv: [:null]const ?[*:0]const u8, directory: ?[:0]const u8) noreturn {
    if (directory) |path| _ = c.chdir(path.ptr);
    const null_fd = c.open("/dev/null", .{ .ACCMODE = .RDWR });
    if (null_fd >= 0) {
        _ = c.dup2(null_fd, 0);
        _ = c.dup2(null_fd, 1);
        _ = c.dup2(null_fd, 2);
    }
    _ = execvp(argv[0].?, argv.ptr);
    c._exit(exec_failed_code);
}

test "a spawned program leaves no zombie behind" {
    try spawnDetached(std.testing.allocator, &.{"/bin/true"}, null);
    // No child is left to wait for: the first child was reaped and the
    // program itself belongs to init. ECHILD shows as -1.
    var status: c_int = 0;
    const result = c.waitpid(-1, &status, std.posix.W.NOHANG);
    try std.testing.expectEqual(@as(c.pid_t, -1), result);
}

test "the program really runs, in the given directory" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const directory = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    const absolute = try std.Io.Dir.cwd().realPathFileAlloc(std.testing.io, directory, std.testing.allocator);
    defer std.testing.allocator.free(absolute);

    try spawnDetached(std.testing.allocator, &.{ "/bin/sh", "-c", "touch marker" }, absolute);
    var waited: u32 = 0;
    while (waited < 200) : (waited += 1) {
        if (tmp.dir.access(std.testing.io, "marker", .{})) |_| return else |_| {}
        std.testing.io.sleep(.fromMilliseconds(10), .awake) catch {};
    }
    return error.TestUnexpectedResult;
}

test "an empty command is refused and a missing program is not an error" {
    try std.testing.expectError(error.EmptyCommand, spawnDetached(std.testing.allocator, &.{}, null));
    try spawnDetached(std.testing.allocator, &.{"/nonexistent/program"}, null);
}
