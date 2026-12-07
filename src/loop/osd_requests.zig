// SPDX-License-Identifier: GPL-3.0-or-later
//! Answers the `volume` and `brightness` commands. They work whether or not
//! the OSD is on; the OSD (when on) shows the change because it follows the
//! volume and the backlight, not because of the command.

const std = @import("std");
const schema = @import("../config/schema.zig");
const protocol = @import("../ipc/protocol.zig");
const server_module = @import("../ipc/server.zig");
const Sources = @import("sources.zig").Sources;
const brightness_control = @import("../brightness/brightness_control.zig");
const osd_commands = @import("../osd/osd_commands.zig");

/// A reply line built in place, so answering needs no allocator.
pub const Reply = struct {
    buffer: [protocol.max_reply_length]u8 = undefined,
    length: usize = 0,

    /// The reply line, ending in a newline.
    pub fn text(self: *const Reply) []const u8 {
        return self.buffer[0..self.length];
    }
};

/// Runs `command` (volume or brightness) for `request` and builds the reply.
pub fn replyFor(
    io: std.Io,
    sources: *Sources,
    osd: *const schema.Osd,
    command: protocol.Command,
    request: *const server_module.Request,
) Reply {
    var reply = Reply{};
    const line = switch (command) {
        .volume => volumeLine(&reply.buffer, sources, request),
        .brightness => brightnessLine(&reply.buffer, io, osd, request),
        else => unreachable,
    };
    reply.length = line.len;
    return reply;
}

fn volumeLine(buffer: []u8, sources: *Sources, request: *const server_module.Request) []const u8 {
    const change = osd_commands.parse(.volume, request.argument(), request.value()) catch {
        return copyLine(buffer, osd_commands.volume_usage);
    };
    const level = sources.audio.changeVolume(change) catch |err| {
        std.log.warn("volume: {s}", .{@errorName(err)});
        return errorLine(buffer, "cannot change the volume: no audio output");
    };
    return osd_commands.volumeReply(buffer, level) catch unreachable;
}

fn brightnessLine(buffer: []u8, io: std.Io, osd: *const schema.Osd, request: *const server_module.Request) []const u8 {
    const change = osd_commands.parse(.brightness, request.argument(), request.value()) catch {
        return copyLine(buffer, osd_commands.brightness_usage);
    };
    const percent = brightness_control.apply(io, osd, change) catch |err| {
        std.log.warn("brightness: {s}", .{@errorName(err)});
        return errorLine(buffer, @errorName(err));
    };
    return osd_commands.brightnessReply(buffer, percent) catch unreachable;
}

// The reply is read from the buffer, so fixed text is copied into it.
fn copyLine(buffer: []u8, line: []const u8) []const u8 {
    @memcpy(buffer[0..line.len], line);
    return buffer[0..line.len];
}

// Always fits: the buffer holds a whole reply.
fn errorLine(buffer: []u8, message: []const u8) []const u8 {
    return protocol.errorReply(buffer, message) catch unreachable;
}

test "fixed text is copied into the reply buffer" {
    var buffer: [protocol.max_reply_length]u8 = undefined;
    try std.testing.expectEqualStrings(osd_commands.volume_usage, copyLine(&buffer, osd_commands.volume_usage));
}

test "an error line names the problem" {
    var buffer: [protocol.max_reply_length]u8 = undefined;
    try std.testing.expectEqualStrings("err NoBacklight\n", errorLine(&buffer, "NoBacklight"));
}
