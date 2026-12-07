// SPDX-License-Identifier: GPL-3.0-or-later
//! Changes the backlight. First through logind (`SetBrightness` on the
//! session, so no root is needed); when logind is missing or refuses, by
//! writing the sysfs file, which works only with the right permissions.

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const Backlight = @import("backlight.zig").Backlight;
const schema = @import("../config/schema.zig");

const logind_name = "org.freedesktop.login1";
const session_path = "/org/freedesktop/login1/session/auto";
const session_interface = "org.freedesktop.login1.Session";
const subsystem = "backlight";

/// Both ways failed; the first is logind's reason, which is the usual one.
pub const SetError = error{CannotSetBrightness};

/// Sets the backlight's raw level. Logs nothing: the caller handles the error.
pub fn setRaw(io: std.Io, backlight: *const Backlight, raw: u32) SetError!void {
    if (setThroughLogind(backlight, raw)) return else |_| {}
    // logind is optional (a minimal system has none), so the file is the second try.
    backlight.writeRaw(io, raw) catch return error.CannotSetBrightness;
}

// Opens the system bus for this one call: brightness changes are rare, and
// a bus kept open only for them would sit idle.
fn setThroughLogind(backlight: *const Backlight, raw: u32) !void {
    const bus = try Bus.openSystem();
    defer bus.close();
    var name_buffer: [schema.max_name_length + 1]u8 = undefined;
    const name = try std.fmt.bufPrintSentinel(&name_buffer, "{s}", .{backlight.name.slice()}, 0);
    const call = try bus.newMethodCall(logind_name, session_path, session_interface, "SetBrightness");
    defer call.unref();
    try call.appendString(subsystem);
    try call.appendString(name);
    try call.appendUint32(raw);
    const reply = try bus.call(call);
    reply.unref();
}
