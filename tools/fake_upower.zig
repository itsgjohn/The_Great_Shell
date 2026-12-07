// SPDX-License-Identifier: GPL-3.0-or-later
//! `fake-upower`: a stand-in for UPower's display device for the indicator
//! checks. It claims `org.freedesktop.UPower` on the system bus (the one
//! `DBUS_SYSTEM_BUS_ADDRESS` names), exports the display device with the
//! given charge and state, and changes them whenever a line such as
//! `55 discharging` arrives on stdin, announcing it with
//! `PropertiesChanged`. A line `absent` makes the battery not present, and
//! `time <to empty> <to full>` sets the estimates in seconds (at start 7500
//! to empty, none to full).
//! Usage: fake-upower <percent> <state>
//! where state is a name (`charging`, `discharging`, `full`) or UPower's number.

const std = @import("std");
const dbus = @import("dbus");
const Bus = dbus.Bus;
const Message = dbus.Message;

const service_name = "org.freedesktop.UPower";
const device_path = "/org/freedesktop/UPower/devices/DisplayDevice";
const device_interface_name = "org.freedesktop.UPower.Device";
const properties_interface_name = "org.freedesktop.DBus.Properties";
const usage_text = "Usage: fake-upower <percent> <state>\n";
const usage_status = 2;
const failure_status = 1;
/// Longest stdin line understood.
const line_capacity = 64;
const stdin_fd = 0;

/// UPower's `State` numbers, by the names the check uses.
const state_names = [_][]const u8{ "unknown", "charging", "discharging", "empty", "full", "pending-charge", "pending-discharge" };

/// What the device reports.
const Device = struct {
    present: bool = true,
    percentage: f64,
    state: u32,
    time_to_empty: i64 = start_time_to_empty_seconds,
    time_to_full: i64 = 0,
};

/// Two hours and five minutes, which the popout check reads as "2 h 05 min".
const start_time_to_empty_seconds = 7500;

var device: Device = undefined;

/// Claims the name, exports the device and serves until killed.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 3) return usage(init.io);
    const percentage = std.fmt.parseFloat(f64, args[1]) catch return usage(init.io);
    const state = parseState(args[2]) orelse return usage(init.io);
    device = .{ .percentage = percentage, .state = state };

    const bus = Bus.openSystem() catch |err| {
        std.log.err("cannot open the system bus: {s}", .{@errorName(err)});
        return failure_status;
    };
    defer bus.close();
    if (try bus.requestName(service_name) != .owned) {
        std.log.err("{s} is already taken", .{service_name});
        return failure_status;
    }
    const object = try dbus.ExportedObject.create(init.gpa, bus, device_path, &device_interface, null);
    defer object.destroy();
    try serve(bus);
    return 0;
}

fn usage(io: std.Io) !u8 {
    try std.Io.File.stderr().writeStreamingAll(io, usage_text);
    return usage_status;
}

/// Reads a state name or number.
fn parseState(text: []const u8) ?u32 {
    for (state_names, 0..) |name, number| {
        if (std.mem.eql(u8, text, name)) return @intCast(number);
    }
    return std.fmt.parseInt(u32, text, 10) catch null;
}

// Waits for bus traffic and stdin lines until killed. Once stdin closes it
// only serves the bus.
fn serve(bus: Bus) !void {
    var stdin_open = true;
    var line_buffer: [line_capacity]u8 = undefined;
    var line_len: usize = 0;
    while (true) {
        var poll_fds = [_]std.posix.pollfd{
            .{ .fd = try bus.fd(), .events = try bus.events(), .revents = 0 },
            .{ .fd = if (stdin_open) stdin_fd else -1, .events = std.posix.POLL.IN, .revents = 0 },
        };
        const timeout_ms = try bus.timeoutMs() orelse -1;
        _ = try std.posix.poll(&poll_fds, timeout_ms);
        try bus.process();
        if (poll_fds[1].revents == 0) continue;
        const count = try std.posix.read(stdin_fd, line_buffer[line_len..]);
        if (count == 0) {
            stdin_open = false;
            continue;
        }
        line_len = try handleLines(bus, &line_buffer, line_len + count);
    }
}

// Applies every complete line in the buffer and returns how many bytes of an
// unfinished line remain at its start.
fn handleLines(bus: Bus, buffer: *[line_capacity]u8, len: usize) !usize {
    var start: usize = 0;
    while (std.mem.indexOfScalarPos(u8, buffer[0..len], start, '\n')) |end| {
        try applyLine(bus, buffer[start..end]);
        start = end + 1;
    }
    const rest = len - start;
    std.mem.copyForwards(u8, buffer[0..rest], buffer[start..len]);
    // A line that fills the buffer without ending is garbage; drop it.
    return if (rest == line_capacity) 0 else rest;
}

fn applyLine(bus: Bus, line: []const u8) !void {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    const first = words.next() orelse return;
    if (std.mem.eql(u8, first, "absent")) {
        device.present = false;
        return announce(bus);
    }
    if (std.mem.eql(u8, first, "time")) {
        device.time_to_empty = std.fmt.parseInt(i64, words.next() orelse return, 10) catch return;
        device.time_to_full = std.fmt.parseInt(i64, words.next() orelse return, 10) catch return;
        return announce(bus);
    }
    device.present = true;
    device.percentage = std.fmt.parseFloat(f64, first) catch return;
    if (words.next()) |state_text| device.state = parseState(state_text) orelse return;
    try announce(bus);
}

// Sends PropertiesChanged with every property, which is what UPower does
// when something moves.
fn announce(bus: Bus) !void {
    const signal = try bus.newSignal(device_path, properties_interface_name, "PropertiesChanged");
    defer signal.unref();
    try signal.appendString(device_interface_name);
    try signal.openContainer(.array, "{sv}");
    try appendEntry(signal, "IsPresent", "b");
    try appendEntry(signal, "Percentage", "d");
    try appendEntry(signal, "State", "u");
    try appendEntry(signal, "TimeToEmpty", "x");
    try appendEntry(signal, "TimeToFull", "x");
    try signal.closeContainer();
    try signal.appendStringArray(&.{});
    try bus.send(signal);
}

fn appendEntry(message: Message, comptime name: [:0]const u8, comptime signature: [:0]const u8) !void {
    try message.openContainer(.dict_entry, "sv");
    try message.appendString(name);
    try message.openContainer(.variant, signature);
    try appendValue(message, name);
    try message.closeContainer();
    try message.closeContainer();
}

fn appendValue(message: Message, name: []const u8) !void {
    if (std.mem.eql(u8, name, "IsPresent")) return message.appendBool(device.present);
    if (std.mem.eql(u8, name, "Percentage")) return message.appendDouble(device.percentage);
    if (std.mem.eql(u8, name, "TimeToEmpty")) return message.appendInt64(device.time_to_empty);
    if (std.mem.eql(u8, name, "TimeToFull")) return message.appendInt64(device.time_to_full);
    return message.appendUint32(device.state);
}

fn getIsPresent(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendBool(device.present);
}

fn getPercentage(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendDouble(device.percentage);
}

fn getState(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendUint32(device.state);
}

fn getTimeToEmpty(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendInt64(device.time_to_empty);
}

fn getTimeToFull(_: ?*anyopaque, value: Message) anyerror!void {
    try value.appendInt64(device.time_to_full);
}

const device_interface: dbus.Interface = .{
    .name = device_interface_name,
    .properties = &.{
        .{ .name = "IsPresent", .signature = "b", .get = getIsPresent },
        .{ .name = "Percentage", .signature = "d", .get = getPercentage },
        .{ .name = "State", .signature = "u", .get = getState },
        .{ .name = "TimeToEmpty", .signature = "x", .get = getTimeToEmpty },
        .{ .name = "TimeToFull", .signature = "x", .get = getTimeToFull },
    },
};

test "states are read by name or number" {
    try std.testing.expectEqual(@as(?u32, 2), parseState("discharging"));
    try std.testing.expectEqual(@as(?u32, 4), parseState("full"));
    try std.testing.expectEqual(@as(?u32, 1), parseState("1"));
    try std.testing.expectEqual(@as(?u32, null), parseState("sideways"));
}
