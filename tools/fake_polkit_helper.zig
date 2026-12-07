// SPDX-License-Identifier: GPL-3.0-or-later
//! `fake-polkit-helper`: stands in for polkit's `polkit-agent-helper-1` in
//! the checks. It speaks the helper's line protocol on stdin and stdout:
//! reads the user and cookie (both as lines with `--socket-activated`, else
//! the user is the argument and only the cookie is read), asks
//! `PAM_PROMPT_ECHO_OFF Password: `, and ends with `SUCCESS` only when the
//! answer is `ryoku-test`, else `PAM_ERROR_MSG Authentication failure` and
//! `FAILURE`. It checks no real password and tells no polkitd anything.
//! Usage: fake-polkit-helper --socket-activated | fake-polkit-helper <user>

const std = @import("std");
const linux = std.os.linux;

/// The only password the fake accepts.
pub const test_password = "ryoku-test";
const usage_text = "Usage: fake-polkit-helper --socket-activated | fake-polkit-helper <user>\n";
const success_status = 0;
const failure_status = 1;
const usage_status = 2;
const line_capacity = 512;

/// Runs one conversation; see the file comment.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) {
        try std.Io.File.stderr().writeStreamingAll(init.io, usage_text);
        return usage_status;
    }
    var line: [line_capacity]u8 = undefined;
    if (std.mem.eql(u8, args[1], "--socket-activated")) {
        _ = readLine(&line) orelse return failure_status; // the user
    }
    _ = readLine(&line) orelse return failure_status; // the cookie

    try writeAll("PAM_PROMPT_ECHO_OFF Password: \n");
    const answer = readLine(&line) orelse return failure_status;
    const accepted = std.mem.eql(u8, answer, test_password);
    std.crypto.secureZero(u8, &line);
    try writeAll(verdict(accepted));
    return if (accepted) success_status else failure_status;
}

/// The lines that end the conversation.
pub fn verdict(accepted: bool) []const u8 {
    return if (accepted) "SUCCESS\n" else "PAM_ERROR_MSG Authentication failure\nFAILURE\n";
}

// Reads stdin one byte at a time up to a newline, so nothing meant for a
// later read is taken early. Null at the end of input or for a line too
// long.
fn readLine(buffer: []u8) ?[]const u8 {
    var len: usize = 0;
    while (len < buffer.len) {
        var byte: [1]u8 = undefined;
        const result = linux.read(0, &byte, 1);
        switch (linux.errno(result)) {
            .SUCCESS => {},
            .INTR => continue,
            else => return null,
        }
        if (result == 0) return null;
        if (byte[0] == '\n') return buffer[0..len];
        buffer[len] = byte[0];
        len += 1;
    }
    return null;
}

fn writeAll(bytes: []const u8) !void {
    var written: usize = 0;
    while (written < bytes.len) {
        const result = linux.write(1, bytes[written..].ptr, bytes.len - written);
        switch (linux.errno(result)) {
            .SUCCESS => written += result,
            .INTR => continue,
            else => return error.WriteFailed,
        }
    }
}

test "only success ends with SUCCESS" {
    try std.testing.expectEqualStrings("SUCCESS\n", verdict(true));
    try std.testing.expect(std.mem.endsWith(u8, verdict(false), "FAILURE\n"));
}
