// SPDX-License-Identifier: GPL-3.0-or-later
//! One caller's prompt across its life, from `BeginPrompting` to
//! `StopPrompting`: who called, their callback object, the secret exchange
//! (set up once and reused for every prompt of the session) and the merged
//! prompt properties.

const std = @import("std");
const secret_exchange = @import("secret_exchange.zig");
const exchange_wire = @import("exchange_wire.zig");
const prompt_props = @import("prompt_props.zig");

pub const Wire = exchange_wire.Wire;
const SecretExchange = secret_exchange.SecretExchange;

/// Room for a bus name or object path; gcr's are far shorter.
const bus_text_capacity = 256;

/// A bus name or object path kept inside its owner, with the closing 0 byte
/// sd-bus wants.
pub const BusText = struct {
    bytes: [bus_text_capacity]u8 = @splat(0),
    len: usize = 0,

    /// Copies `text`; refuses text that does not fit rather than cutting it,
    /// as a cut name would point somewhere else.
    pub fn of(text: []const u8) error{BusTextTooLong}!BusText {
        if (text.len >= bus_text_capacity) return error.BusTextTooLong;
        var result = BusText{};
        @memcpy(result.bytes[0..text.len], text);
        result.len = text.len;
        return result;
    }

    /// The text. Borrows from `self`.
    pub fn slice(self: *const BusText) [:0]const u8 {
        return self.bytes[0..self.len :0];
    }
};

/// Where a session is in gcr's protocol.
pub const State = enum {
    free,
    /// `BeginPrompting` was answered; the opening `PromptReady` is due.
    opening,
    /// Open, no prompt shown.
    idle,
    /// A prompt waits for the user.
    prompting,
    /// `StopPrompting` was answered; `PromptDone` is due, then the slot frees.
    closing,
};

/// One caller's session. A free one holds no keys.
pub const Session = struct {
    state: State = .free,
    sender: BusText = .{},
    callback: BusText = .{},
    exchange: ?SecretExchange = null,
    props: prompt_props.Props = .{},
    prompt_type: prompt_props.PromptType = .password,
    serial: u32 = 0,

    /// Starts a session for `sender`'s callback object at `callback_path`
    /// with a fresh key pair. The opening `PromptReady` is left due.
    pub fn open(self: *Session, io: std.Io, sender: []const u8, callback_path: []const u8) !void {
        self.release();
        const sender_text = try BusText.of(sender);
        const callback_text = try BusText.of(callback_path);
        self.* = .{
            .state = .opening,
            .sender = sender_text,
            .callback = callback_text,
            .exchange = try SecretExchange.generate(io),
        };
    }

    /// Zeroes the keys and frees the slot.
    pub fn release(self: *Session) void {
        if (self.exchange) |*exchange| exchange.deinit();
        self.* = .{};
    }

    /// True when this open session belongs to `sender`'s `callback_path`.
    pub fn matches(self: *const Session, sender: []const u8, callback_path: []const u8) bool {
        if (self.state == .free) return false;
        return std.mem.eql(u8, self.sender.slice(), sender) and std.mem.eql(u8, self.callback.slice(), callback_path);
    }

    /// Writes the opening exchange string (our public key).
    pub fn begin(self: *const Session, wire: *Wire) !void {
        const exchange = &(self.exchange orelse return error.NoExchange);
        try exchange.begin(wire);
    }

    /// Takes the caller's exchange string, deriving the key on the first one.
    /// A caller has no secret to send us, so one that came along is dropped.
    pub fn receive(self: *Session, text: []const u8) !void {
        const exchange = if (self.exchange) |*open_exchange| open_exchange else return error.NoExchange;
        var unwanted = secret_exchange.SecretBuffer{};
        defer unwanted.clear();
        _ = try exchange.receive(text, &unwanted);
    }

    /// Writes the reply exchange string, with `secret` encrypted when set.
    pub fn send(self: *const Session, io: std.Io, secret: ?[]const u8, wire: *Wire) !void {
        const exchange = &(self.exchange orelse return error.NoExchange);
        try exchange.send(io, secret, wire);
    }
};

/// The first free session of `sessions`, if any.
pub fn findFree(sessions: []Session) ?*Session {
    for (sessions) |*session| {
        if (session.state == .free) return session;
    }
    return null;
}

test "a session matches only its own caller and path" {
    var session = Session{};
    try std.testing.expect(!session.matches("", ""));
    try session.open(std.testing.io, ":1.5", "/org/gnome/keyring/Prompt/p1");
    defer session.release();
    try std.testing.expectEqual(State.opening, session.state);
    try std.testing.expect(session.matches(":1.5", "/org/gnome/keyring/Prompt/p1"));
    try std.testing.expect(!session.matches(":1.6", "/org/gnome/keyring/Prompt/p1"));
    try std.testing.expect(!session.matches(":1.5", "/org/gnome/keyring/Prompt/p2"));
}

test "release frees the slot and forgets the keys" {
    var sessions: [2]Session = @splat(.{});
    const first = findFree(&sessions).?;
    try first.open(std.testing.io, ":1.5", "/p");
    try std.testing.expect(findFree(&sessions).? == &sessions[1]);
    first.release();
    try std.testing.expectEqual(State.free, first.state);
    try std.testing.expect(first.exchange == null);
    var wire = Wire{};
    try std.testing.expectError(error.NoExchange, first.begin(&wire));
}

test "names that do not fit are refused, not cut" {
    const long: [bus_text_capacity]u8 = @splat('a');
    try std.testing.expectError(error.BusTextTooLong, BusText.of(&long));
    try std.testing.expectEqualStrings("/p", (try BusText.of("/p")).slice());
}
