// SPDX-License-Identifier: GPL-3.0-or-later
//! The `BeginAuthentication` calls waiting for an answer. polkitd may ask
//! again before the first request is done (two apps at once); the agent
//! shows one at a time, oldest first, and keeps the others here with the
//! call it must still reply to.

const std = @import("std");
const Message = @import("../dbus/message.zig").Message;
const BoundedText = @import("../notifications/bounded_text.zig").BoundedText;
const identity = @import("identity.zig");
const conversation = @import("conversation.zig");

/// Requests kept at once; more are refused.
pub const capacity = 8;
/// Room for an action id such as `org.freedesktop.systemd1.manage-units`.
const action_capacity = 256;
/// Room for polkitd's message to the user.
const message_capacity = 1024;

pub const ActionId = BoundedText(action_capacity);
pub const ActionMessage = BoundedText(message_capacity);

/// One request from polkitd.
pub const Request = struct {
    /// The call to reply to, kept with `Message.ref`.
    call: Message,
    action_id: ActionId,
    message: ActionMessage,
    cookie: conversation.Cookie,
    /// The login name to authenticate as.
    user: identity.UserName,
};

/// Requests in arrival order. Owns each request's call reference until
/// `remove` hands it back.
pub const RequestQueue = struct {
    items: [capacity]Request = undefined,
    len: usize = 0,

    /// Adds `request` at the end; fails when full.
    pub fn push(self: *RequestQueue, request: Request) !void {
        if (self.len == capacity) return error.QueueFull;
        self.items[self.len] = request;
        self.len += 1;
    }

    /// The oldest request, which is the one shown.
    pub fn first(self: *RequestQueue) ?*Request {
        if (self.len == 0) return null;
        return &self.items[0];
    }

    /// Where the request with `cookie` is, if queued.
    pub fn find(self: *const RequestQueue, cookie: []const u8) ?usize {
        for (self.items[0..self.len], 0..) |*request, index| {
            if (std.mem.eql(u8, request.cookie.slice(), cookie)) return index;
        }
        return null;
    }

    /// Takes the request at `index` out; the caller replies to its call and
    /// unrefs it.
    pub fn remove(self: *RequestQueue, index: usize) Request {
        const request = self.items[index];
        std.mem.copyForwards(Request, self.items[index .. self.len - 1], self.items[index + 1 .. self.len]);
        self.len -= 1;
        return request;
    }
};

// Requests whose call is never read, for testing the order alone.
fn testRequest(cookie: []const u8) Request {
    return .{
        .call = undefined,
        .action_id = ActionId.of("org.test.action"),
        .message = ActionMessage.of("Test"),
        .cookie = conversation.Cookie.of(cookie),
        .user = identity.UserName.of("alice"),
    };
}

test "requests leave in order and by cookie" {
    var queue = RequestQueue{};
    try queue.push(testRequest("a"));
    try queue.push(testRequest("b"));
    try queue.push(testRequest("c"));
    try std.testing.expectEqual(@as(?usize, 1), queue.find("b"));
    try std.testing.expectEqual(@as(?usize, null), queue.find("z"));
    try std.testing.expectEqualStrings("b", queue.remove(1).cookie.slice());
    try std.testing.expectEqualStrings("a", queue.first().?.cookie.slice());
    _ = queue.remove(0);
    try std.testing.expectEqualStrings("c", queue.first().?.cookie.slice());
}

test "a full queue refuses more" {
    var queue = RequestQueue{};
    for (0..capacity) |_| try queue.push(testRequest("x"));
    try std.testing.expectError(error.QueueFull, queue.push(testRequest("y")));
}
