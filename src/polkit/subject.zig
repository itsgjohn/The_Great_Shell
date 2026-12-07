// SPDX-License-Identifier: GPL-3.0-or-later
//! Who the agent speaks for. polkitd ties an agent to a login session: the
//! `unix-session` subject with its `session-id`. The id comes from
//! `XDG_SESSION_ID` when the session manager set it, else from logind's
//! `GetSessionByPID` for our own process. Also the locale polkitd uses for
//! the action messages it sends.

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const BoundedText = @import("../notifications/bounded_text.zig").BoundedText;

/// logind session ids are short ("2", "c1"); this leaves room.
const session_id_capacity = 64;
pub const SessionId = BoundedText(session_id_capacity);

/// What polkitd gets when the environment names no locale.
pub const default_locale = "en_US.UTF-8";
/// The locale variables, most specific first.
pub const locale_variables = [_][]const u8{ "LC_ALL", "LC_MESSAGES", "LANG" };

const logind_name = "org.freedesktop.login1";
const logind_path = "/org/freedesktop/login1";
const logind_manager = "org.freedesktop.login1.Manager";
const logind_session = "org.freedesktop.login1.Session";
const properties_interface = "org.freedesktop.DBus.Properties";

/// The locale to send: the first non-empty of `values` (the variables in
/// `locale_variables` order), else `default_locale`.
pub fn chooseLocale(values: []const ?[]const u8) []const u8 {
    for (values) |value| {
        const text = value orelse continue;
        if (text.len > 0) return text;
    }
    return default_locale;
}

/// Our session id: `from_environment` when set, else asked of logind on
/// `bus` (a blocking call; the agent starts rarely).
pub fn findSessionId(bus: Bus, from_environment: ?[]const u8) !SessionId {
    if (from_environment) |id| {
        if (id.len > 0) return SessionId.of(id);
    }
    const session_path = try sessionPathOfPid(bus);
    defer session_path.unref();
    return sessionIdAt(bus, try session_path.readObjectPath());
}

// GetSessionByPID(u pid) -> o; the reply holds the path, freed by the caller.
fn sessionPathOfPid(bus: Bus) !Message {
    const request = try bus.newMethodCall(logind_name, logind_path, logind_manager, "GetSessionByPID");
    defer request.unref();
    const pid: u32 = @intCast(std.c.getpid());
    try request.appendUint32(pid);
    return bus.call(request);
}

// The `Id` property of the session at `path`.
fn sessionIdAt(bus: Bus, path: [:0]const u8) !SessionId {
    const request = try bus.newMethodCall(logind_name, path, properties_interface, "Get");
    defer request.unref();
    try request.appendString(logind_session);
    try request.appendString("Id");
    const reply = try bus.call(request);
    defer reply.unref();
    if (!try reply.enterContainer(.variant, "s")) return error.InvalidReply;
    return SessionId.of(try reply.readString());
}

/// Appends the subject `(sa{sv})`: `unix-session` with `session-id`.
pub fn appendSubject(message: Message, session_id: *const SessionId) !void {
    var buffer: [session_id_capacity + 1]u8 = undefined;
    const id = try std.fmt.bufPrintSentinel(&buffer, "{s}", .{session_id.slice()}, 0);
    try message.openContainer(.structure, "sa{sv}");
    try message.appendString("unix-session");
    try message.openContainer(.array, "{sv}");
    try message.openContainer(.dict_entry, "sv");
    try message.appendString("session-id");
    try message.openContainer(.variant, "s");
    try message.appendString(id);
    try message.closeContainer();
    try message.closeContainer();
    try message.closeContainer();
    try message.closeContainer();
}

test "the first set locale variable wins" {
    try std.testing.expectEqualStrings("de_DE.UTF-8", chooseLocale(&.{ null, "de_DE.UTF-8", "en_GB.UTF-8" }));
    try std.testing.expectEqualStrings("C", chooseLocale(&.{ "", null, "C" }));
    try std.testing.expectEqualStrings(default_locale, chooseLocale(&.{ null, null, null }));
}
