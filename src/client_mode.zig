// SPDX-License-Identifier: GPL-3.0-or-later
//! `ryoku-shell <command>`: passes the words to the running daemon and turns its
//! answer into output and an exit status that scripts can rely on.

const std = @import("std");
const cli = @import("cli.zig");
const client = @import("ipc/client.zig");
const protocol = @import("ipc/protocol.zig");

const failure_status = 1;
const error_prefix = "ryoku-shell: ";
/// Room to gather a message before it is written out.
const output_buffer_size = 256;

/// Sends `args` to the daemon at `socket_path`, prints what comes back and
/// returns the exit status.
pub fn run(io: std.Io, socket_path: []const u8, args: []const []const u8) !u8 {
    var stdout_buffer: [output_buffer_size]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(io, &stdout_buffer);
    var stderr_buffer: [output_buffer_size]u8 = undefined;
    var stderr = std.Io.File.stderr().writerStreaming(io, &stderr_buffer);

    const status = try exchange(io, socket_path, args, &stdout.interface, &stderr.interface);
    try stdout.interface.flush();
    try stderr.interface.flush();
    return status;
}

// Does the work of `run` with writers the caller chooses and flushes.
fn exchange(
    io: std.Io,
    socket_path: []const u8,
    args: []const []const u8,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
) !u8 {
    var line_buffer: [protocol.max_line_length]u8 = undefined;
    const line = cli.joinCommand(&line_buffer, args) catch |err| {
        try stderr.print(error_prefix ++ "cannot send the command: {s}\n", .{@errorName(err)});
        return failure_status;
    };
    const reply = client.sendCommand(io, socket_path, line) catch |err| {
        try reportSendError(stderr, socket_path, err);
        return failure_status;
    };
    return report(protocol.classifyReply(reply.text()), stdout, stderr);
}

fn reportSendError(stderr: *std.Io.Writer, socket_path: []const u8, err: anyerror) !void {
    if (err == error.DaemonNotReachable) {
        return stderr.print(
            error_prefix ++ "daemon not reachable at {s} (is `ryoku-shell daemon` running?)\n",
            .{socket_path},
        );
    }
    try stderr.print(error_prefix ++ "no answer from the daemon: {s}\n", .{@errorName(err)});
}

// Prints the daemon's answer and returns the matching exit status.
fn report(result: protocol.ClientResult, stdout: *std.Io.Writer, stderr: *std.Io.Writer) !u8 {
    switch (result) {
        .ok => return 0,
        .output => |text| {
            try stdout.print("{s}\n", .{text});
            return 0;
        },
        .failure => |message| {
            try stderr.print("{s}\n", .{message});
            return failure_status;
        },
    }
}

// Checks what one answer prints and returns.
fn expectReport(reply: []const u8, status: u8, out: []const u8, err: []const u8) !void {
    var stdout_buffer: [output_buffer_size]u8 = undefined;
    var stdout: std.Io.Writer = .fixed(&stdout_buffer);
    var stderr_buffer: [output_buffer_size]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&stderr_buffer);

    try std.testing.expectEqual(status, try report(protocol.classifyReply(reply), &stdout, &stderr));
    try std.testing.expectEqualStrings(out, stdout.buffered());
    try std.testing.expectEqualStrings(err, stderr.buffered());
}

test "ok prints nothing and succeeds" {
    try expectReport("ok\n", 0, "", "");
}

test "an error reply goes to stderr and fails" {
    try expectReport("err unknown command: bogus\n", failure_status, "", "unknown command: bogus\n");
}

test "any other reply goes to stdout" {
    try expectReport("some text\n", 0, "some text\n", "");
}

test "without a daemon the user is told where it was looked for" {
    var stdout_buffer: [output_buffer_size]u8 = undefined;
    var stdout: std.Io.Writer = .fixed(&stdout_buffer);
    var stderr_buffer: [output_buffer_size]u8 = undefined;
    var stderr: std.Io.Writer = .fixed(&stderr_buffer);
    const socket_path = ".zig-cache/tmp/no-daemon.sock";

    const status = try exchange(std.testing.io, socket_path, &.{"ping"}, &stdout, &stderr);

    try std.testing.expectEqual(@as(u8, failure_status), status);
    try std.testing.expectEqualStrings(
        "ryoku-shell: daemon not reachable at .zig-cache/tmp/no-daemon.sock " ++
            "(is `ryoku-shell daemon` running?)\n",
        stderr.buffered(),
    );
}
