// SPDX-License-Identifier: GPL-3.0-or-later
//! The PolicyKit authentication agent on the system bus. It registers with
//! polkitd for our login session; polkitd then calls
//! `BeginAuthentication(action_id, message, icon_name, details, cookie,
//! identities)` when an app asks for rights that need a password, and waits
//! for the reply: an empty one when the user authenticated, an error when
//! not. The PAM conversation runs in polkit's privileged helper (see
//! `conversation.zig`), which tells polkitd the result itself. One request is
//! shown at a time; others wait in `request_queue.zig`.
//!
//! It draws nothing: a surface reads `activePrompt` and calls `answer` or
//! `cancel`. Passwords go straight to the helper and are never logged.

const std = @import("std");
const posix = std.posix;
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const Interface = @import("../dbus/interface.zig").Interface;
const ExportedObject = @import("../dbus/object.zig").ExportedObject;
const callbacks = @import("../dbus/callbacks.zig");
const schema = @import("../config/schema.zig");
const helper_process = @import("helper_process.zig");
const identity = @import("identity.zig");
const subject = @import("subject.zig");
const request_queue = @import("request_queue.zig");
const Conversation = @import("conversation.zig").Conversation;

const log = std.log.scoped(.polkit);

/// polkitd's names, and the path and interface we serve.
pub const authority_name = "org.freedesktop.PolicyKit1";
pub const authority_path = "/org/freedesktop/PolicyKit1/Authority";
pub const authority_interface = "org.freedesktop.PolicyKit1.Authority";
pub const agent_path = "/org/freedesktop/PolicyKit1/AuthenticationAgent";
pub const agent_interface_name = "org.freedesktop.PolicyKit1.AuthenticationAgent";
/// The error polkitd expects from an agent, and its texts (upstream's).
pub const failed_error = "org.freedesktop.PolicyKit1.Error.Failed";
const failed_text = "authentication failed";
const cancelled_text = "cancelled by user";
const no_identity_text = "no unix-user identity found";
const busy_text = "too many authentication requests";

/// What the agent needs besides the bus.
pub const Options = struct {
    /// `[polkit]`: the helper binary and socket.
    config: schema.Polkit,
    /// `XDG_SESSION_ID`, when set.
    session_id: ?[]const u8 = null,
    /// The locale polkitd writes its messages in.
    locale: []const u8 = subject.default_locale,
};

/// Where registration with polkitd stands.
pub const Registration = enum { pending, registered, refused };

/// The request being shown. Borrows from the agent until the next
/// `process...`, `answer` or `cancel`.
pub const ActivePrompt = struct {
    /// Changes with every new request, so a surface can clear its field.
    serial: u32,
    action_id: []const u8,
    /// polkitd's text, such as "Authentication is required to ...".
    message: []const u8,
    /// Who the password is for.
    user: []const u8,
    /// The helper's question; empty until it asks.
    question: []const u8,
    /// The helper waits for an answer.
    awaiting_answer: bool,
    /// The answer may be shown while typed.
    echo: bool,
    info: []const u8,
    /// The last error line, such as "Authentication failed. Try again.".
    error_text: []const u8,
};

/// How a request ended, for its reply.
const Outcome = enum { gained, failed, cancelled };

/// The running agent. Lives on the heap because the exported object and
/// the conversation point into it. Make with `open` or `start`, free with
/// `stop`.
pub const Agent = struct {
    allocator: std.mem.Allocator,
    bus: Bus,
    object: *ExportedObject,
    config: schema.Polkit,
    session_id: subject.SessionId,
    registration: Registration = .pending,
    requests: request_queue.RequestQueue = .{},
    /// The first request's conversation, once started.
    conversation: ?Conversation = null,
    serial: u32 = 0,
    /// Set when what `activePrompt` gives changed; the owner clears it.
    changed: bool = false,

    /// Connects to the system bus and registers there. Fails (after
    /// logging why) when there is no helper or no bus. Free with `stop`.
    pub fn open(allocator: std.mem.Allocator, options: Options) !*Agent {
        const location = locationOf(&options.config);
        if (!helper_process.isAvailable(location)) {
            log.warn("polkit: no helper at {s} or {s}, not registering", .{ location.socket, location.binary });
            return error.NoHelper;
        }
        const bus = Bus.openSystem() catch |err| {
            log.warn("polkit: no system bus ({s}), not registering", .{@errorName(err)});
            return err;
        };
        return start(allocator, bus, options) catch |err| {
            log.warn("polkit: cannot register: {s}", .{@errorName(err)});
            return err;
        };
    }

    /// Serves on `bus`, which the agent owns from now on (also when this
    /// fails), and asks polkitd to register it. The answer arrives during
    /// a later `processBus`.
    pub fn start(allocator: std.mem.Allocator, bus: Bus, options: Options) !*Agent {
        errdefer bus.close();
        const session_id = try subject.findSessionId(bus, options.session_id);
        const self = try allocator.create(Agent);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .bus = bus, .object = undefined, .config = options.config, .session_id = session_id };
        self.object = try ExportedObject.create(allocator, bus, agent_path, &interface_description, self);
        errdefer self.object.destroy();
        try self.register(options.locale);
        return self;
    }

    /// Fails every open request, unregisters, leaves the bus and frees.
    pub fn stop(self: *Agent) void {
        if (self.conversation) |*conversation| conversation.stop();
        self.conversation = null;
        while (self.requests.len > 0) self.reply(self.requests.remove(0).call, .cancelled);
        if (self.registration == .registered) self.unregister();
        // The object goes before the bus: see `watcher.zig`.
        self.object.destroy();
        self.bus.close();
        self.allocator.destroy(self);
    }

    /// What to `poll` for on the bus right now.
    pub fn busPollFd(self: *const Agent) !posix.pollfd {
        return .{ .fd = try self.bus.fd(), .events = try self.bus.events(), .revents = 0 };
    }

    /// The helper's fd to poll for reading, or null when none runs.
    pub fn helperFd(self: *const Agent) ?posix.fd_t {
        const conversation = self.conversation orelse return null;
        return conversation.helperFd();
    }

    /// Milliseconds until the bus needs `processBus` anyway; -1 for never.
    pub fn timeoutMs(self: *const Agent) !i32 {
        return (try self.bus.timeoutMs()) orelse -1;
    }

    /// Handles the bus, then starts the next request if none is shown.
    pub fn processBus(self: *Agent) !void {
        try self.bus.process();
        self.startNext();
    }

    /// Reads the helper and replies to polkitd once the request is decided.
    pub fn processHelper(self: *Agent) void {
        const conversation = if (self.conversation) |*shown| shown else return;
        const event = conversation.readHelper() catch |err| {
            log.warn("polkit: the helper broke: {s}", .{@errorName(err)});
            return self.decide(.failed);
        };
        switch (event) {
            .none => {},
            .changed => self.changed = true,
            .retrying => {
                log.info("polkit: failure", .{});
                self.changed = true;
            },
            .gained => self.decide(.gained),
            .failed => self.decide(.failed),
        }
    }

    /// The request being shown, if any.
    pub fn activePrompt(self: *const Agent) ?ActivePrompt {
        const conversation = if (self.conversation) |*shown| shown else return null;
        const request = &self.requests.items[0];
        return .{
            .serial = self.serial,
            .action_id = request.action_id.slice(),
            .message = request.message.slice(),
            .user = request.user.slice(),
            .question = conversation.prompt.slice(),
            .awaiting_answer = conversation.awaiting_answer,
            .echo = conversation.echo,
            .info = conversation.info.slice(),
            .error_text = conversation.error_text.slice(),
        };
    }

    /// Sends the user's answer to the helper's question. The caller zeroes
    /// its copy of `secret`.
    pub fn answer(self: *Agent, secret: []const u8) !void {
        const conversation = if (self.conversation) |*shown| shown else return error.NoRequest;
        try conversation.answer(secret);
        self.changed = true;
    }

    /// The user cancelled the shown request.
    pub fn cancel(self: *Agent) void {
        if (self.conversation == null) return;
        log.info("polkit: cancelled", .{});
        self.decide(.cancelled);
    }

    // Ends the shown request with `outcome` and starts the next one.
    fn decide(self: *Agent, outcome: Outcome) void {
        if (outcome != .cancelled) log.info("polkit: {s}", .{if (outcome == .gained) "success" else "failure"});
        self.finishFirst(outcome);
        self.startNext();
    }

    fn finishFirst(self: *Agent, outcome: Outcome) void {
        if (self.conversation) |*conversation| conversation.stop();
        self.conversation = null;
        self.changed = true;
        self.reply(self.requests.remove(0).call, outcome);
    }

    fn startNext(self: *Agent) void {
        while (self.conversation == null) {
            const request = self.requests.first() orelse return;
            log.info("polkit: request {s}", .{request.action_id.slice()});
            if (self.startConversation(request)) |conversation| {
                self.conversation = conversation;
                self.serial +%= 1;
                self.changed = true;
            } else |err| {
                log.warn("polkit: cannot start the helper: {s}", .{@errorName(err)});
                log.info("polkit: failure", .{});
                self.finishFirst(.failed);
            }
        }
    }

    fn startConversation(self: *Agent, request: *const request_queue.Request) !Conversation {
        var conversation = try Conversation.init(locationOf(&self.config), request.user, request.cookie.slice());
        try conversation.start();
        return conversation;
    }

    // Replies to a kept BeginAuthentication call and drops it.
    fn reply(self: *Agent, call: Message, outcome: Outcome) void {
        defer call.unref();
        if (!call.expectsReply()) return;
        const message = switch (outcome) {
            .gained => call.newReply(),
            .failed => call.newErrorReply(failed_error, failed_text),
            .cancelled => call.newErrorReply(failed_error, cancelled_text),
        } catch |err| {
            log.warn("polkit: cannot reply: {s}", .{@errorName(err)});
            return;
        };
        defer message.unref();
        self.bus.send(message) catch |err| log.warn("polkit: cannot reply: {s}", .{@errorName(err)});
    }

    // RegisterAuthenticationAgent((sa{sv}) subject, s locale, s path).
    fn register(self: *Agent, locale: []const u8) !void {
        var locale_buffer: [schema.max_name_length + 1]u8 = undefined;
        const locale_z = std.fmt.bufPrintSentinel(&locale_buffer, "{s}", .{locale}, 0) catch
            try std.fmt.bufPrintSentinel(&locale_buffer, "{s}", .{subject.default_locale}, 0);
        const message = try self.bus.newMethodCall(authority_name, authority_path, authority_interface, "RegisterAuthenticationAgent");
        defer message.unref();
        try subject.appendSubject(message, &self.session_id);
        try message.appendString(locale_z);
        try message.appendString(agent_path);
        try callbacks.callAsync(self.allocator, self.bus, message, onRegisterReply, self);
    }

    // UnregisterAuthenticationAgent((sa{sv}) subject, s path); best effort,
    // as the bus closes right after.
    fn unregister(self: *Agent) void {
        const message = self.bus.newMethodCall(authority_name, authority_path, authority_interface, "UnregisterAuthenticationAgent") catch return;
        defer message.unref();
        subject.appendSubject(message, &self.session_id) catch return;
        message.appendString(agent_path) catch return;
        // Not worth a warning: polkitd drops agents whose connection closes.
        self.bus.send(message) catch {};
    }

    fn beginAuthentication(self: *Agent, call: Message) !void {
        const action_id = try call.readString();
        const text = try call.readString();
        _ = try call.readString(); // the icon name; the card has its own
        try call.skip("a{ss}"); // details, for apps; not shown
        const cookie = try call.readString();
        const uids = try identity.readUnixUsers(call);
        const uid = identity.chooseUid(uids.slice(), identity.currentUid()) orelse return self.refuse(call, no_identity_text);
        const user = identity.userName(uid) orelse return self.refuse(call, no_identity_text);
        var request: request_queue.Request = .{
            .call = call.ref(),
            .action_id = .of(action_id),
            .message = .of(text),
            .cookie = .of(cookie),
            .user = user,
        };
        if (cookie.len > request.cookie.bytes.len) {
            request.call.unref();
            return self.refuse(call, failed_text);
        }
        self.requests.push(request) catch {
            request.call.unref();
            return self.refuse(call, busy_text);
        };
        return error.ReplyLater;
    }

    // Replies with polkit's error right away; the request is not queued.
    fn refuse(self: *Agent, call: Message, text: [:0]const u8) !void {
        log.warn("polkit: refused a request: {s}", .{text});
        const message = try call.newErrorReply(failed_error, text);
        defer message.unref();
        try self.bus.send(message);
        return error.ReplyLater;
    }

    fn cancelAuthentication(self: *Agent, call: Message) !void {
        const cookie = try call.readString();
        const index = self.requests.find(cookie) orelse return;
        log.info("polkit: cancelled", .{});
        if (index == 0 and self.conversation != null) return self.finishFirst(.cancelled);
        self.reply(self.requests.remove(index).call, .cancelled);
    }
};

// The helper's location; borrows the paths from `config`.
fn locationOf(config: *const schema.Polkit) helper_process.Location {
    return .{ .binary = config.helper.slice(), .socket = config.helper_socket.slice() };
}

fn onRegisterReply(context: ?*anyopaque, message: Message) void {
    const self = agentFrom(context);
    const error_name = message.errorName() orelse {
        self.registration = .registered;
        log.info("polkit: agent registered", .{});
        return;
    };
    self.registration = .refused;
    if (std.mem.eql(u8, error_name, failed_error)) {
        log.warn("polkit: another agent is registered", .{});
    } else {
        log.warn("polkit: cannot register: {s}", .{error_name});
    }
    if (message.errorMessage()) |text| log.debug("polkit: polkitd said: {s}", .{text});
}

fn agentFrom(context: ?*anyopaque) *Agent {
    return @ptrCast(@alignCast(context.?));
}

fn onBeginAuthentication(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    try agentFrom(context).beginAuthentication(call);
}

fn onCancelAuthentication(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    try agentFrom(context).cancelAuthentication(call);
}

const interface_description: Interface = .{
    .name = agent_interface_name,
    .methods = &.{
        .{ .name = "BeginAuthentication", .in_signature = "sssa{ss}sa(sa{sv})", .handler = onBeginAuthentication },
        .{ .name = "CancelAuthentication", .in_signature = "s", .handler = onCancelAuthentication },
    },
};
