// SPDX-License-Identifier: GPL-3.0-or-later
//! `fake-logind`: a stand-in for logind's session for the brightness checks.
//! It claims `org.freedesktop.login1` on the system bus (the one
//! `DBUS_SYSTEM_BUS_ADDRESS` names), exports `/org/freedesktop/login1/session/auto`
//! and, on `SetBrightness("backlight", name, value)`, writes the value into
//! `<backlight dir>/<name>/brightness`, as the real logind does for the kernel.
//! It also exports the manager at `/org/freedesktop/login1` for the power
//! menu: `CanSuspend`, `CanReboot` and `CanPowerOff` answer "yes" unless an
//! argument says otherwise, and `Suspend`, `Reboot`, `PowerOff` and
//! `TerminateSession` log one line each (`Suspend`, `Reboot`, `PowerOff`,
//! `TerminateSession <id>`) without doing anything.
//! Usage: fake-logind <backlight dir> [CanSuspend=<answer>] [CanReboot=<answer>] [CanPowerOff=<answer>]

const std = @import("std");
const dbus = @import("dbus");
const Bus = dbus.Bus;
const Message = dbus.Message;

const service_name = "org.freedesktop.login1";
const session_path = "/org/freedesktop/login1/session/auto";
const session_interface_name = "org.freedesktop.login1.Session";
const manager_path = "/org/freedesktop/login1";
const manager_interface_name = "org.freedesktop.login1.Manager";
const default_answer = "yes";
const max_answer_length = 16;
const backlight_subsystem = "backlight";
const usage_text = "Usage: fake-logind <backlight dir> [CanSuspend=<answer>] [CanReboot=<answer>] [CanPowerOff=<answer>]\n";
const usage_status = 2;
const failure_status = 1;
const path_capacity = 512;

var io: std.Io = undefined;
var backlight_dir: []const u8 = undefined;

/// What `CanSuspend`, `CanReboot` and `CanPowerOff` answer.
const Answers = struct {
    suspend_answer: []const u8 = default_answer,
    reboot_answer: []const u8 = default_answer,
    power_off_answer: []const u8 = default_answer,
};
var answers = Answers{};

/// Claims the name, exports the session and serves until killed.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        try std.Io.File.stderr().writeStreamingAll(init.io, usage_text);
        return usage_status;
    }
    io = init.io;
    backlight_dir = args[1];
    for (args[2..]) |argument| {
        if (!readAnswer(argument)) {
            try std.Io.File.stderr().writeStreamingAll(init.io, usage_text);
            return usage_status;
        }
    }

    const bus = Bus.openSystem() catch |err| {
        std.log.err("cannot open the system bus: {s}", .{@errorName(err)});
        return failure_status;
    };
    defer bus.close();
    if (try bus.requestName(service_name) != .owned) {
        std.log.err("{s} is already taken", .{service_name});
        return failure_status;
    }
    const object = try dbus.ExportedObject.create(init.gpa, bus, session_path, &session_interface, null);
    defer object.destroy();
    const manager = try dbus.ExportedObject.create(init.gpa, bus, manager_path, &manager_interface, null);
    defer manager.destroy();
    while (true) {
        var poll_fds = [_]std.posix.pollfd{.{ .fd = try bus.fd(), .events = try bus.events(), .revents = 0 }};
        _ = try std.posix.poll(&poll_fds, try bus.timeoutMs() orelse -1);
        try bus.process();
    }
}

// SetBrightness(s subsystem, s name, u value): only backlights are faked.
fn setBrightness(_: ?*anyopaque, call: Message, _: Message) anyerror!void {
    const subsystem = try call.readString();
    const name = try call.readString();
    const value = try call.readUint32();
    if (!std.mem.eql(u8, subsystem, backlight_subsystem)) return error.UnknownSubsystem;
    var path_buffer: [path_capacity]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "{s}/{s}/brightness", .{ backlight_dir, name });
    var text_buffer: [16]u8 = undefined;
    const text = try std.fmt.bufPrint(&text_buffer, "{d}\n", .{value});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text });
    std.log.info("SetBrightness {s} {d}", .{ name, value });
}

const session_interface: dbus.Interface = .{
    .name = session_interface_name,
    .methods = &.{
        .{ .name = "SetBrightness", .in_signature = "ssu", .handler = setBrightness },
    },
};

// Takes one `CanX=answer` argument; false when it is not one.
fn readAnswer(argument: []const u8) bool {
    const separator = std.mem.indexOfScalar(u8, argument, '=') orelse return false;
    const name = argument[0..separator];
    const value = argument[separator + 1 ..];
    if (value.len == 0 or value.len > max_answer_length) return false;
    if (std.mem.eql(u8, name, "CanSuspend")) {
        answers.suspend_answer = value;
    } else if (std.mem.eql(u8, name, "CanReboot")) {
        answers.reboot_answer = value;
    } else if (std.mem.eql(u8, name, "CanPowerOff")) {
        answers.power_off_answer = value;
    } else return false;
    return true;
}

fn canSuspend(_: ?*anyopaque, _: Message, reply: Message) anyerror!void {
    try appendAnswer(reply, answers.suspend_answer);
}

fn canReboot(_: ?*anyopaque, _: Message, reply: Message) anyerror!void {
    try appendAnswer(reply, answers.reboot_answer);
}

fn canPowerOff(_: ?*anyopaque, _: Message, reply: Message) anyerror!void {
    try appendAnswer(reply, answers.power_off_answer);
}

// The reply wants a null-terminated string, so the answer is copied.
fn appendAnswer(reply: Message, answer: []const u8) !void {
    var buffer: [max_answer_length + 1]u8 = undefined;
    const text = try std.fmt.bufPrintSentinel(&buffer, "{s}", .{answer}, 0);
    try reply.appendString(text);
}

// Suspend(b interactive), Reboot(b) and PowerOff(b): only logged.
fn suspendCalled(_: ?*anyopaque, _: Message, _: Message) anyerror!void {
    std.log.info("Suspend", .{});
}

fn rebootCalled(_: ?*anyopaque, _: Message, _: Message) anyerror!void {
    std.log.info("Reboot", .{});
}

fn powerOffCalled(_: ?*anyopaque, _: Message, _: Message) anyerror!void {
    std.log.info("PowerOff", .{});
}

fn terminateSessionCalled(_: ?*anyopaque, call: Message, _: Message) anyerror!void {
    std.log.info("TerminateSession {s}", .{try call.readString()});
}

const manager_interface: dbus.Interface = .{
    .name = manager_interface_name,
    .methods = &.{
        .{ .name = "CanSuspend", .out_signature = "s", .handler = canSuspend },
        .{ .name = "CanReboot", .out_signature = "s", .handler = canReboot },
        .{ .name = "CanPowerOff", .out_signature = "s", .handler = canPowerOff },
        .{ .name = "Suspend", .in_signature = "b", .handler = suspendCalled },
        .{ .name = "Reboot", .in_signature = "b", .handler = rebootCalled },
        .{ .name = "PowerOff", .in_signature = "b", .handler = powerOffCalled },
        .{ .name = "TerminateSession", .in_signature = "s", .handler = terminateSessionCalled },
    },
};
