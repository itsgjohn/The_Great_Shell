// SPDX-License-Identifier: GPL-3.0-or-later
//! One authentication: the talk with polkit's helper for one request, with
//! up to `max_attempts` tries as upstream allows. It keeps what a prompt
//! surface shows (the helper's question, info and error lines) and passes
//! the typed answer on. The password is written straight to the helper and
//! never kept or logged here.

const std = @import("std");
const helper_protocol = @import("helper_protocol.zig");
const helper_process = @import("helper_process.zig");
const identity = @import("identity.zig");
const BoundedText = @import("../notifications/bounded_text.zig").BoundedText;

const HelperProcess = helper_process.HelperProcess;
const log = std.log.scoped(.polkit);

/// Tries before the request fails, as upstream.
pub const max_attempts = 3;
/// Shown after a wrong password while tries are left (upstream's wording).
pub const retry_text = "Authentication failed. Try again.";

/// Room for the helper's question, such as "Password: ".
const prompt_capacity = 256;
/// Room for an info or error line.
const paragraph_capacity = 1024;
/// polkit cookies are a few dozen bytes; longer ones are refused.
const cookie_capacity = 256;

pub const Prompt = BoundedText(prompt_capacity);
pub const Paragraph = BoundedText(paragraph_capacity);
pub const Cookie = BoundedText(cookie_capacity);

/// What reading the helper led to.
pub const Event = enum {
    /// Nothing the surface or the agent needs to know.
    none,
    /// The question, info or error line changed.
    changed,
    /// This try failed and the next has started.
    retrying,
    /// The helper reported success; polkitd already knows.
    gained,
    /// The last try failed.
    failed,
};

/// One request's conversation. Make with `init`, then `start`; end with
/// `stop`.
pub const Conversation = struct {
    location: helper_process.Location,
    user: identity.UserName,
    cookie: Cookie,
    helper: ?HelperProcess = null,
    lines: helper_protocol.LineBuffer = .{},
    /// Tries that already failed.
    failed_attempts: u8 = 0,
    /// The helper said SUCCESS in this try.
    gained: bool = false,
    /// The helper waits for an answer to `prompt`.
    awaiting_answer: bool = false,
    /// The answer may be shown while typed (not a password).
    echo: bool = false,
    prompt: Prompt = .{},
    info: Paragraph = .{},
    error_text: Paragraph = .{},

    /// A conversation for `user` and `cookie` with the helper at `location`,
    /// whose paths must outlive it. Fails when the cookie is too long to
    /// keep whole.
    pub fn init(location: helper_process.Location, user: identity.UserName, cookie: []const u8) !Conversation {
        if (cookie.len > cookie_capacity) return error.CookieTooLong;
        return .{ .location = location, .user = user, .cookie = Cookie.of(cookie) };
    }

    /// Starts the helper for the next try.
    pub fn start(self: *Conversation) !void {
        self.lines.reset();
        self.gained = false;
        self.awaiting_answer = false;
        self.prompt = .{};
        self.helper = try HelperProcess.open(self.location, self.user.slice(), self.cookie.slice());
    }

    /// Ends the conversation, stopping the helper if it still runs.
    pub fn stop(self: *Conversation) void {
        if (self.helper) |*helper| helper.close();
        self.helper = null;
        self.awaiting_answer = false;
    }

    /// The helper's fd to poll, or null between tries.
    pub fn helperFd(self: *const Conversation) ?std.posix.fd_t {
        const helper = self.helper orelse return null;
        return helper.read_fd;
    }

    /// Sends the user's answer to the waiting question. `secret` must not
    /// hold a newline, which would end the answer early.
    pub fn answer(self: *Conversation, secret: []const u8) !void {
        if (!self.awaiting_answer) return error.NoQuestion;
        if (std.mem.indexOfScalar(u8, secret, '\n') != null) return error.InvalidAnswer;
        const helper = self.helper orelse return error.NoQuestion;
        self.awaiting_answer = false;
        try helper.write(secret);
        try helper.write("\n");
    }

    /// Reads what the helper has written. At the helper's end, it decides
    /// the try: `gained`, `retrying` (the next helper has started) or
    /// `failed`.
    pub fn readHelper(self: *Conversation) !Event {
        const helper = self.helper orelse return .none;
        var event = Event.none;
        while (true) {
            const space = self.lines.freeSpace();
            if (space.len == 0) return error.LineTooLong;
            const count = helper.read(space) catch |err| {
                if (err == error.WouldBlock) return event;
                return err;
            };
            if (count == 0) return self.finishAttempt();
            self.lines.filled(count);
            while (self.lines.nextLine()) |line| {
                if (self.handleLine(line)) event = .changed;
            }
        }
    }

    // True when what a surface shows changed.
    fn handleLine(self: *Conversation, line: []const u8) bool {
        const parsed = helper_protocol.parseLine(line);
        var text_buffer: [paragraph_capacity]u8 = undefined;
        const text = helper_protocol.unescape(parsed.text, &text_buffer);
        switch (parsed.kind) {
            .prompt_hidden, .prompt_shown => {
                self.prompt = Prompt.of(text);
                self.echo = parsed.kind == .prompt_shown;
                self.awaiting_answer = true;
            },
            .info => self.info = Paragraph.of(text),
            .error_message => self.error_text = Paragraph.of(text),
            .success => self.gained = true,
            .failure => self.gained = false,
            .other => {
                // Upstream shows unknown lines as information.
                log.debug("polkit: helper said something unknown", .{});
                self.info = Paragraph.of(text);
            },
        }
        return parsed.kind != .success and parsed.kind != .failure;
    }

    fn finishAttempt(self: *Conversation) !Event {
        self.stop();
        if (self.gained) return .gained;
        self.failed_attempts += 1;
        if (self.failed_attempts >= max_attempts) return .failed;
        self.error_text = Paragraph.of(retry_text);
        try self.start();
        return .retrying;
    }
};

const testing = std.testing;
const test_script = @import("test_script.zig");
/// How long a test waits for the helper.
const test_wait_ms = 5000;

/// A fake helper: reads the user and cookie, asks once, says SUCCESS only
/// for `ryoku-test`.
const fake_helper_text =
    \\#!/bin/sh
    \\read -r user
    \\read -r cookie
    \\printf 'PAM_TEXT_INFO Hello\\040%s\n' "$user"
    \\printf 'PAM_PROMPT_ECHO_OFF Password: \n'
    \\read -r answer
    \\if [ "$answer" = ryoku-test ]; then echo SUCCESS; else echo 'PAM_ERROR_MSG Wrong'; echo FAILURE; fi
    \\
;

// Reads until something other than `none` or `changed` happens, or until
// the helper asks.
fn waitFor(conversation: *Conversation, wanted: Event) !void {
    while (true) {
        if (wanted == .changed and conversation.awaiting_answer) return;
        var poll_fds = [_]std.posix.pollfd{.{ .fd = conversation.helperFd().?, .events = std.posix.POLL.IN, .revents = 0 }};
        if (try std.posix.poll(&poll_fds, test_wait_ms) == 0) return error.Timeout;
        const event = try conversation.readHelper();
        if (event == wanted and wanted != .changed) return;
        if (event != .none and event != .changed) return error.UnexpectedEvent;
    }
}

fn startFake(tmp: *testing.TmpDir, paths: *[2][]u8) !Conversation {
    paths[0] = try test_script.write(tmp, "helper", fake_helper_text);
    paths[1] = try test_script.absolutePath(tmp, "no-socket");
    var conversation = try Conversation.init(.{ .binary = paths[0], .socket = paths[1] }, identity.UserName.of("alice"), "c00kie");
    try conversation.start();
    return conversation;
}

test "the right password gains the authorisation" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths: [2][]u8 = undefined;
    var conversation = try startFake(&tmp, &paths);
    defer for (paths) |path| testing.allocator.free(path);
    defer conversation.stop();

    try waitFor(&conversation, .changed);
    try testing.expectEqualStrings("Password: ", conversation.prompt.slice());
    try testing.expectEqualStrings("Hello alice", conversation.info.slice());
    try testing.expect(!conversation.echo);
    try conversation.answer("ryoku-test");
    try waitFor(&conversation, .gained);
}

test "wrong passwords retry, then fail after the last try" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var paths: [2][]u8 = undefined;
    var conversation = try startFake(&tmp, &paths);
    defer for (paths) |path| testing.allocator.free(path);
    defer conversation.stop();

    for (0..max_attempts - 1) |_| {
        try waitFor(&conversation, .changed);
        try conversation.answer("wrong");
        try waitFor(&conversation, .retrying);
        try testing.expectEqualStrings(retry_text, conversation.error_text.slice());
    }
    try waitFor(&conversation, .changed);
    try conversation.answer("wrong");
    try waitFor(&conversation, .failed);
    try testing.expect(conversation.helperFd() == null);
}

test "answers need a question and no newline" {
    var conversation = try Conversation.init(.{ .binary = "", .socket = "" }, identity.UserName.of("alice"), "c");
    try testing.expectError(error.NoQuestion, conversation.answer("x"));
    conversation.awaiting_answer = true;
    try testing.expectError(error.InvalidAnswer, conversation.answer("a\nb"));
    const long_cookie: [cookie_capacity + 1]u8 = @splat('c');
    try testing.expectError(error.CookieTooLong, Conversation.init(.{ .binary = "", .socket = "" }, identity.UserName.of("a"), &long_cookie));
}
