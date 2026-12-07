// SPDX-License-Identifier: GPL-3.0-or-later
//! What the shell and its password-checking child say to each other over two
//! pipes: the shell writes the password and closes its end; the child reads
//! it to the end, runs PAM and answers with one result byte.

const std = @import("std");
const linux = std.os.linux;

/// The verdict of one password check.
pub const AuthResult = enum(u8) {
    /// PAM accepted the password and the account.
    accepted = 'y',
    /// PAM said no: a wrong password, or an account that may not log in.
    rejected = 'n',
    /// The check itself broke (no PAM service, the child died, timeout).
    failed = 'e',
};

/// The byte the child writes for `result`.
pub fn encode(result: AuthResult) u8 {
    return @backingInt(result);
}

/// Reads the child's answer: what `read` returned (`count` bytes into
/// `byte`). No byte or an unknown one means the check broke.
pub fn decode(count: usize, byte: u8) AuthResult {
    if (count != 1) return .failed;
    return std.enums.fromInt(AuthResult, byte) orelse .failed;
}

/// Reads from `fd` until the writer closes it, into `buffer`. Returns the
/// bytes read, or an error when more than `buffer` holds arrive.
pub fn readAll(fd: linux.fd_t, buffer: []u8) error{ TooLong, ReadFailed }![]u8 {
    var len: usize = 0;
    while (true) {
        if (len == buffer.len) {
            // Full: only the end of the input may follow.
            var extra: [1]u8 = undefined;
            const extra_count = readSome(fd, &extra) catch return error.ReadFailed;
            if (extra_count == 0) return buffer[0..len];
            return error.TooLong;
        }
        const count = readSome(fd, buffer[len..]) catch return error.ReadFailed;
        if (count == 0) return buffer[0..len];
        len += count;
    }
}

/// Writes all of `bytes` to `fd`.
pub fn writeAll(fd: linux.fd_t, bytes: []const u8) error{WriteFailed}!void {
    var written: usize = 0;
    while (written < bytes.len) {
        const result = linux.write(fd, bytes[written..].ptr, bytes.len - written);
        switch (linux.errno(result)) {
            .SUCCESS => written += result,
            .INTR => continue,
            else => return error.WriteFailed,
        }
    }
}

/// One `read`, retried when a signal interrupts it.
pub fn readSome(fd: linux.fd_t, buffer: []u8) error{ReadFailed}!usize {
    while (true) {
        const result = linux.read(fd, buffer.ptr, buffer.len);
        switch (linux.errno(result)) {
            .SUCCESS => return result,
            .INTR => continue,
            else => return error.ReadFailed,
        }
    }
}

const testing = std.testing;

test "every result survives the trip through one byte" {
    for ([_]AuthResult{ .accepted, .rejected, .failed }) |result| {
        try testing.expectEqual(result, decode(1, encode(result)));
    }
}

test "no byte or a strange byte means the check broke" {
    try testing.expectEqual(AuthResult.failed, decode(0, 'y'));
    try testing.expectEqual(AuthResult.failed, decode(1, 'x'));
}

test "the password is read to the end and too much is refused" {
    var fds: [2]linux.fd_t = undefined;
    try testing.expectEqual(@as(usize, 0), linux.pipe2(&fds, .{ .CLOEXEC = true }));
    defer _ = linux.close(fds[0]);
    try writeAll(fds[1], "ryoku-test");
    _ = linux.close(fds[1]);
    var buffer: [16]u8 = undefined;
    try testing.expectEqualStrings("ryoku-test", try readAll(fds[0], &buffer));

    var more: [2]linux.fd_t = undefined;
    try testing.expectEqual(@as(usize, 0), linux.pipe2(&more, .{ .CLOEXEC = true }));
    defer _ = linux.close(more[0]);
    try writeAll(more[1], "abc");
    _ = linux.close(more[1]);
    var small: [2]u8 = undefined;
    try testing.expectError(error.TooLong, readAll(more[0], &small));
}
