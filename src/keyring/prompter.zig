// SPDX-License-Identifier: GPL-3.0-or-later
//! The GNOME keyring system prompter on the session bus: it owns
//! `org.gnome.keyring.SystemPrompter` and serves gcr's
//! `org.gnome.keyring.internal.Prompter`, which gnome-keyring-daemon drives
//! when it needs the keyring password. It draws nothing: a surface reads
//! `activePrompt` and hands the user's answer to `answer`.
//!
//! gcr's contract: `BeginPrompting(o callback)` registers the caller's
//! callback object, and we then call its `PromptReady("", {}, exchange)` once
//! to start the secret exchange; `PerformPrompt(o callback, s type, a{sv}
//! props, s exchange)` shows a prompt and returns at once, the answer going
//! back later as `PromptReady(reply, props, exchange)` with the secret
//! encrypted inside `exchange`; `StopPrompting(o callback)` ends it and we
//! answer with `PromptDone()`.

const std = @import("std");
const posix = std.posix;
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const Interface = @import("../dbus/interface.zig").Interface;
const ExportedObject = @import("../dbus/object.zig").ExportedObject;
const callbacks = @import("../dbus/callbacks.zig");
const prompt_session = @import("prompt_session.zig");
const prompt_props = @import("prompt_props.zig");

const Session = prompt_session.Session;
const log = std.log.scoped(.keyring);

/// The bus name, object path and interfaces of gcr's prompter protocol.
pub const service_name = "org.gnome.keyring.SystemPrompter";
pub const object_path = "/org/gnome/keyring/Prompter";
pub const interface_name = "org.gnome.keyring.internal.Prompter";
pub const callback_interface_name = "org.gnome.keyring.internal.Prompter.Callback";

/// How many callers may hold a prompt open at once; gnome-keyring uses one.
const max_sessions = 4;

/// Why a prompter could not start.
pub const StartError = error{NameTaken};

/// The prompt waiting for the user. Borrows from the prompter until the next
/// `process` or `answer`.
pub const ActivePrompt = struct {
    /// Changes with every `PerformPrompt`, so an answer meant for an older
    /// prompt can be told apart.
    serial: u32,
    prompt_type: prompt_props.PromptType,
    props: *const prompt_props.Props,
};

/// The user's answer to the active prompt.
pub const Answer = struct {
    /// Continue (true) or cancel (false).
    accepted: bool,
    /// The typed password, for an accepted password prompt. Encrypted before
    /// it goes on the bus; the caller zeroes its own copy.
    secret: []const u8 = "",
    /// The checkbox state, sent back only when the prompt has a checkbox.
    choice: bool = false,
};

/// The running prompter. Lives on the heap because the exported object
/// points at it. Make with `open` or `start`, free with `stop`.
pub const Prompter = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    bus: Bus,
    object: *ExportedObject,
    sessions: [max_sessions]Session = @splat(.{}),
    /// The session whose prompt is shown, if any.
    active: ?usize = null,
    last_serial: u32 = 0,

    /// Connects to the session bus and serves there. Fails (after logging
    /// why) when there is no bus or the name is taken. Free with `stop`.
    pub fn open(allocator: std.mem.Allocator, io: std.Io) !*Prompter {
        const bus = Bus.openSession() catch |err| {
            log.warn("keyring: no session bus ({s}), not prompting", .{@errorName(err)});
            return err;
        };
        return start(allocator, io, bus) catch |err| {
            if (err == error.NameTaken) {
                log.warn("keyring: {s} is taken, not prompting", .{service_name});
            } else {
                log.warn("keyring: cannot serve: {s}", .{@errorName(err)});
            }
            return err;
        };
    }

    /// Serves on `bus`, which the prompter owns from now on (also when this
    /// fails). Fails with `error.NameTaken` when another prompter runs.
    pub fn start(allocator: std.mem.Allocator, io: std.Io, bus: Bus) !*Prompter {
        errdefer bus.close();
        const self = try allocator.create(Prompter);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .io = io, .bus = bus, .object = undefined };
        self.object = try ExportedObject.create(allocator, bus, object_path, &interface_description, self);
        errdefer self.object.destroy();
        if (try bus.requestName(service_name) == .taken) return error.NameTaken;
        log.info("keyring: prompter serving", .{});
        return self;
    }

    /// Leaves the bus (giving up the name), zeroes every key and frees.
    pub fn stop(self: *Prompter) void {
        // The object goes before the bus: see `watcher.zig`.
        self.object.destroy();
        self.bus.close();
        for (&self.sessions) |*session| session.release();
        self.allocator.destroy(self);
    }

    /// What to `poll` for on the bus right now.
    pub fn pollFd(self: *const Prompter) !posix.pollfd {
        return .{ .fd = try self.bus.fd(), .events = try self.bus.events(), .revents = 0 };
    }

    /// Milliseconds until the bus needs `process` anyway; -1 for never.
    pub fn timeoutMs(self: *const Prompter) !i32 {
        return (try self.bus.timeoutMs()) orelse -1;
    }

    /// Handles the bus, then sends the callbacks the calls asked for. They
    /// go after the method replies, as gcr only listens once its call has
    /// returned.
    pub fn process(self: *Prompter) !void {
        try self.bus.process();
        for (&self.sessions) |*session| {
            switch (session.state) {
                .opening => self.sendOpening(session),
                .closing => self.sendDone(session),
                .free, .idle, .prompting => {},
            }
        }
    }

    /// The prompt waiting for an answer, if any.
    pub fn activePrompt(self: *const Prompter) ?ActivePrompt {
        const index = self.active orelse return null;
        const session = &self.sessions[index];
        return .{ .serial = session.serial, .prompt_type = session.prompt_type, .props = &session.props };
    }

    /// Sends `reply` for the active prompt back to its caller. Does nothing
    /// when no prompt waits.
    pub fn answer(self: *Prompter, reply: Answer) !void {
        const index = self.active orelse return;
        self.active = null;
        const session = &self.sessions[index];
        session.state = .idle;
        // A cancelled prompt still carries our public key, never a secret.
        const secret: ?[]const u8 = if (reply.accepted and session.prompt_type == .password) reply.secret else null;
        var wire: prompt_session.Wire = .{};
        try session.send(self.io, secret, &wire);
        log.info("keyring: reply {s}", .{if (reply.accepted) "yes" else "no"});
        const choice: ?bool = if (session.props.hasChoice()) reply.choice else null;
        try self.callReady(session, if (reply.accepted) "yes" else "no", choice, &wire);
    }

    fn sendOpening(self: *Prompter, session: *Session) void {
        session.state = .idle;
        var wire: prompt_session.Wire = .{};
        session.begin(&wire) catch |err| {
            log.warn("keyring: cannot begin the exchange: {s}", .{@errorName(err)});
            return;
        };
        self.callReady(session, "", null, &wire) catch |err| {
            log.warn("keyring: cannot call PromptReady: {s}", .{@errorName(err)});
        };
    }

    fn sendDone(self: *Prompter, session: *Session) void {
        defer session.release();
        log.info("keyring: done", .{});
        const message = self.newCallback(session, "PromptDone") catch |err| {
            log.warn("keyring: cannot call PromptDone: {s}", .{@errorName(err)});
            return;
        };
        defer message.unref();
        callbacks.callAsync(self.allocator, self.bus, message, ignoreReply, null) catch |err| {
            log.warn("keyring: cannot call PromptDone: {s}", .{@errorName(err)});
        };
    }

    // PromptReady(s reply, a{sv} props, s exchange) on the caller's callback.
    fn callReady(self: *Prompter, session: *const Session, reply: [:0]const u8, choice: ?bool, wire: *const prompt_session.Wire) !void {
        const message = try self.newCallback(session, "PromptReady");
        defer message.unref();
        try message.appendString(reply);
        try message.openContainer(.array, "{sv}");
        if (choice) |chosen| {
            try message.openContainer(.dict_entry, "sv");
            try message.appendString("choice-chosen");
            try message.openContainer(.variant, "b");
            try message.appendBool(chosen);
            try message.closeContainer();
            try message.closeContainer();
        }
        try message.closeContainer();
        try message.appendString(wire.slice());
        try callbacks.callAsync(self.allocator, self.bus, message, logFailedReady, null);
    }

    fn newCallback(self: *Prompter, session: *const Session, member: [:0]const u8) !Message {
        return self.bus.newMethodCall(session.sender.slice(), session.callback.slice(), callback_interface_name, member);
    }

    // The session the caller of `call` opened for `callback_path`.
    fn findSession(self: *Prompter, call: Message, callback_path: []const u8) ?usize {
        const sender = call.sender() orelse return null;
        for (&self.sessions, 0..) |*session, index| {
            if (session.matches(sender, callback_path)) return index;
        }
        return null;
    }

    fn beginPrompting(self: *Prompter, call: Message) !void {
        const callback_path = try call.readObjectPath();
        const sender = call.sender() orelse return error.InvalidArgs;
        if (self.findSession(call, callback_path) != null) return error.AlreadyPrompting;
        const free_session = prompt_session.findFree(&self.sessions) orelse return error.TooManyPrompts;
        try free_session.open(self.io, sender, callback_path);
    }

    fn performPrompt(self: *Prompter, call: Message) !void {
        const callback_path = try call.readObjectPath();
        const index = self.findSession(call, callback_path) orelse return error.UnknownPrompt;
        const prompt_type = prompt_props.PromptType.fromName(try call.readString()) orelse return error.UnknownPromptType;
        const session = &self.sessions[index];
        try session.props.merge(call);
        try session.receive(try call.readString());
        session.prompt_type = prompt_type;
        session.state = .prompting;
        self.last_serial +%= 1;
        session.serial = self.last_serial;
        self.active = index;
        log.info("keyring: prompt {s}", .{@tagName(prompt_type)});
    }

    fn stopPrompting(self: *Prompter, call: Message) !void {
        const callback_path = try call.readObjectPath();
        const index = self.findSession(call, callback_path) orelse return;
        if (self.active == index) self.active = null;
        self.sessions[index].state = .closing;
    }
};

fn ignoreReply(_: ?*anyopaque, _: Message) void {}

fn logFailedReady(_: ?*anyopaque, reply: Message) void {
    const error_name = reply.errorName() orelse return;
    log.warn("keyring: PromptReady failed: {s}", .{error_name});
}

fn prompterFrom(context: ?*anyopaque) *Prompter {
    return @ptrCast(@alignCast(context.?));
}

fn onBeginPrompting(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    try prompterFrom(context).beginPrompting(call);
}

fn onPerformPrompt(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    try prompterFrom(context).performPrompt(call);
}

fn onStopPrompting(context: ?*anyopaque, call: Message, _: Message) anyerror!void {
    try prompterFrom(context).stopPrompting(call);
}

const interface_description: Interface = .{
    .name = interface_name,
    .methods = &.{
        .{ .name = "BeginPrompting", .in_signature = "o", .handler = onBeginPrompting },
        .{ .name = "PerformPrompt", .in_signature = "osa{sv}s", .handler = onPerformPrompt },
        .{ .name = "StopPrompting", .in_signature = "o", .handler = onStopPrompting },
    },
};
