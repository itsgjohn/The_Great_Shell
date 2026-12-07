// SPDX-License-Identifier: GPL-3.0-or-later
//! Checks a password with PAM: `pam_authenticate` and then `pam_acct_mgmt`
//! for one user and service, answering PAM's password questions with the
//! given password. It may block for as long as the PAM modules like, so the
//! shell only calls it in a child process (`auth_check.zig`). This is the
//! only file that touches the PAM C API.

const std = @import("std");
const c = @import("pam_c");
const AuthResult = @import("auth_protocol.zig").AuthResult;

/// Who to check, and with which PAM service files.
pub const Request = struct {
    service: [:0]const u8,
    user: [:0]const u8,
    /// A folder of service files used instead of `/etc/pam.d`, for checks;
    /// null for the system's.
    config_dir: ?[:0]const u8 = null,
};

/// Asks PAM whether `password` lets `request.user` in. Never logs the
/// password; PAM gets its own copies, which it wipes and frees.
pub fn authenticate(request: Request, password: []const u8) AuthResult {
    var answer = Answer{ .password = password };
    const conversation = c.struct_pam_conv{ .conv = converse, .appdata_ptr = &answer };
    var handle: ?*c.pam_handle_t = null;
    const started = if (request.config_dir) |dir|
        c.pam_start_confdir(request.service.ptr, request.user.ptr, &conversation, dir.ptr, &handle)
    else
        c.pam_start(request.service.ptr, request.user.ptr, &conversation, &handle);
    if (started != c.PAM_SUCCESS) return .failed;

    var status = c.pam_authenticate(handle, 0);
    if (status == c.PAM_SUCCESS) status = c.pam_acct_mgmt(handle, 0);
    _ = c.pam_end(handle, status);
    return resultFor(status);
}

/// Sorts PAM's status into the three verdicts: "no" answers about the user
/// or password are a rejection; anything else that is not success means the
/// check itself broke.
pub fn resultFor(status: c_int) AuthResult {
    return switch (status) {
        c.PAM_SUCCESS => .accepted,
        c.PAM_AUTH_ERR,
        c.PAM_USER_UNKNOWN,
        c.PAM_MAXTRIES,
        c.PAM_CRED_INSUFFICIENT,
        c.PAM_ACCT_EXPIRED,
        c.PAM_PERM_DENIED,
        c.PAM_NEW_AUTHTOK_REQD,
        => .rejected,
        else => .failed,
    };
}

/// What the conversation answers with.
const Answer = struct { password: []const u8 };

/// The reply to one PAM message: the password for a hidden prompt, nothing
/// for a visible one (PAM already has the user name), and no reply at all
/// for information and error texts.
pub fn replyText(style: c_int, password: []const u8) ?[]const u8 {
    return switch (style) {
        c.PAM_PROMPT_ECHO_OFF => password,
        c.PAM_PROMPT_ECHO_ON => "",
        else => null,
    };
}

// PAM's conversation callback. PAM frees the replies with `free`, so they
// come from libc's allocator.
fn converse(
    count: c_int,
    messages: [*c][*c]const c.struct_pam_message,
    responses: [*c][*c]c.struct_pam_response,
    data: ?*anyopaque,
) callconv(.c) c_int {
    if (count <= 0 or count > c.PAM_MAX_NUM_MSG) return c.PAM_CONV_ERR;
    const answer: *const Answer = @ptrCast(@alignCast(data orelse return c.PAM_CONV_ERR));
    const reply_count: usize = @intCast(count);
    const memory = std.c.calloc(reply_count, @sizeOf(c.struct_pam_response)) orelse return c.PAM_BUF_ERR;
    const replies: [*]c.struct_pam_response = @ptrCast(@alignCast(memory));
    for (0..reply_count) |index| {
        const text = replyText(messages[index].*.msg_style, answer.password) orelse continue;
        replies[index].resp = copyForPam(text) orelse {
            freeReplies(replies, reply_count);
            return c.PAM_BUF_ERR;
        };
    }
    responses.* = replies;
    return c.PAM_SUCCESS;
}

// A zero-terminated copy in libc memory, or null when out of memory.
fn copyForPam(text: []const u8) ?[*c]u8 {
    const memory = std.c.malloc(text.len + 1) orelse return null;
    const copy: [*]u8 = @ptrCast(memory);
    @memcpy(copy[0..text.len], text);
    copy[text.len] = 0;
    return copy;
}

// Wipes and frees replies, as PAM does with the ones it receives.
fn freeReplies(replies: [*]c.struct_pam_response, count: usize) void {
    for (replies[0..count]) |reply| {
        const text: [*c]u8 = reply.resp orelse continue;
        std.crypto.secureZero(u8, std.mem.span(text));
        std.c.free(text);
    }
    std.c.free(replies);
}

const testing = std.testing;

test "hidden prompts get the password, visible ones nothing, texts no reply" {
    try testing.expectEqualStrings("pw", replyText(c.PAM_PROMPT_ECHO_OFF, "pw").?);
    try testing.expectEqualStrings("", replyText(c.PAM_PROMPT_ECHO_ON, "pw").?);
    try testing.expectEqual(@as(?[]const u8, null), replyText(c.PAM_TEXT_INFO, "pw"));
    try testing.expectEqual(@as(?[]const u8, null), replyText(c.PAM_ERROR_MSG, "pw"));
}

test "the conversation answers a fake PAM's messages" {
    const hidden = c.struct_pam_message{ .msg_style = c.PAM_PROMPT_ECHO_OFF, .msg = "Password: " };
    const info = c.struct_pam_message{ .msg_style = c.PAM_TEXT_INFO, .msg = "hello" };
    const visible = c.struct_pam_message{ .msg_style = c.PAM_PROMPT_ECHO_ON, .msg = "Name: " };
    var messages = [_][*c]const c.struct_pam_message{ &hidden, &info, &visible };
    var answer = Answer{ .password = "ryoku-test" };
    var replies: [*c]c.struct_pam_response = null;
    try testing.expectEqual(@as(c_int, c.PAM_SUCCESS), converse(messages.len, &messages, &replies, &answer));
    defer freeReplies(replies, messages.len);
    try testing.expectEqualStrings("ryoku-test", std.mem.span(replies[0].resp));
    try testing.expect(replies[1].resp == null);
    try testing.expectEqualStrings("", std.mem.span(replies[2].resp));
}

test "a conversation without messages is refused" {
    var answer = Answer{ .password = "x" };
    var replies: [*c]c.struct_pam_response = null;
    try testing.expectEqual(@as(c_int, c.PAM_CONV_ERR), converse(0, null, &replies, &answer));
}

test "PAM statuses sort into accepted, rejected and failed" {
    try testing.expectEqual(AuthResult.accepted, resultFor(c.PAM_SUCCESS));
    try testing.expectEqual(AuthResult.rejected, resultFor(c.PAM_AUTH_ERR));
    try testing.expectEqual(AuthResult.rejected, resultFor(c.PAM_ACCT_EXPIRED));
    try testing.expectEqual(AuthResult.failed, resultFor(c.PAM_SYSTEM_ERR));
    try testing.expectEqual(AuthResult.failed, resultFor(c.PAM_ABORT));
}
