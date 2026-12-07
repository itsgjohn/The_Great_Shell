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

/// Runs `command` (volume or brightness) for `request` and returns the
/// reply line, built in `buffer` (`protocol.max_reply_length` bytes) or a
/// constant, so answering needs no allocator.
pub fn replyFor(
    buffer: []u8,
    io: std.Io,
    sources: *Sources,
    osd: *const schema.Osd,
    command: protocol.Command,
    request: *const server_module.Request,
) []const u8 {
    return switch (command) {
        .volume => volumeLine(buffer, sources, request),
        .brightness => brightnessLine(buffer, io, osd, request),
        else => unreachable,
    };
}

fn volumeLine(buffer: []u8, sources: *Sources, request: *const server_module.Request) []const u8 {
    const change = osd_commands.parse(.volume, request.argument(), request.value()) catch {
        return osd_commands.volume_usage;
    };
    const level = sources.audio.changeVolume(change) catch |err| {
        std.log.warn("volume: {s}", .{@errorName(err)});
        return errorLine(buffer, "cannot change the volume: no audio output");
    };
    return osd_commands.volumeReply(buffer, level) catch unreachable;
}

fn brightnessLine(buffer: []u8, io: std.Io, osd: *const schema.Osd, request: *const server_module.Request) []const u8 {
    const change = osd_commands.parse(.brightness, request.argument(), request.value()) catch {
        return osd_commands.brightness_usage;
    };
    const percent = brightness_control.apply(io, osd, change) catch |err| {
        std.log.warn("brightness: {s}", .{@errorName(err)});
        return errorLine(buffer, @errorName(err));
    };
    return osd_commands.brightnessReply(buffer, percent) catch unreachable;
}

// Always fits: the buffer holds a whole reply.
fn errorLine(buffer: []u8, message: []const u8) []const u8 {
    return protocol.errorReply(buffer, message) catch unreachable;
}

test "an error line names the problem" {
    var buffer: [protocol.max_reply_length]u8 = undefined;
    try std.testing.expectEqualStrings("err NoBacklight\n", errorLine(&buffer, "NoBacklight"));
}
