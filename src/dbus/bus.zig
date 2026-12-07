// SPDX-License-Identifier: GPL-3.0-or-later
//! A connection to a D-Bus bus: opening it, the fd and timeout the event loop
//! polls, bus names, and sending messages or blocking method calls. Signal
//! matches and non-blocking calls are in `callbacks.zig`.

const std = @import("std");
const c = @import("dbus_c");
const result = @import("result.zig");
const message_module = @import("message.zig");

const Message = message_module.Message;
const check = result.check;
const log = std.log.scoped(.dbus);

/// How long a blocking method call waits for its reply. Short, because a
/// stuck peer would freeze the shell for this long.
pub const call_timeout_us: u64 = 2 * std.time.us_per_s;

/// What happened when asking for a well-known bus name.
pub const NameRequest = enum { owned, taken };

/// One bus connection. Copies share the same connection; call `close` once.
pub const Bus = struct {
    handle: *c.sd_bus,

    /// Opens the user's session bus (`DBUS_SESSION_BUS_ADDRESS`, else
    /// `$XDG_RUNTIME_DIR/bus`).
    pub fn openSession() !Bus {
        var handle: ?*c.sd_bus = null;
        _ = try check(c.sd_bus_open_user(&handle));
        return .{ .handle = handle.? };
    }

    /// Opens the system bus (`DBUS_SYSTEM_BUS_ADDRESS`, else the standard
    /// socket), where UPower, NetworkManager and BlueZ live.
    pub fn openSystem() !Bus {
        var handle: ?*c.sd_bus = null;
        _ = try check(c.sd_bus_open_system(&handle));
        return .{ .handle = handle.? };
    }

    /// Opens the bus at `address`, for example `unix:path=/tmp/bus`.
    pub fn openAddress(address: [:0]const u8) !Bus {
        var handle: ?*c.sd_bus = null;
        _ = try check(c.sd_bus_new(&handle));
        errdefer _ = c.sd_bus_unref(handle);
        _ = try check(c.sd_bus_set_address(handle, address.ptr));
        // A bus client says Hello to the daemon and gets a unique name.
        _ = try check(c.sd_bus_set_bus_client(handle, 1));
        _ = try check(c.sd_bus_start(handle));
        return .{ .handle = handle.? };
    }

    /// Sends anything still queued, then closes and frees the connection.
    pub fn close(self: Bus) void {
        _ = c.sd_bus_flush_close_unref(self.handle);
    }

    /// The socket to poll.
    pub fn fd(self: Bus) !std.posix.fd_t {
        return try check(c.sd_bus_get_fd(self.handle));
    }

    /// The poll events to wait for on `fd` right now.
    pub fn events(self: Bus) !i16 {
        return @intCast(try check(c.sd_bus_get_events(self.handle)));
    }

    /// Milliseconds until the bus needs `process` even without fd activity,
    /// or `null` when it has no deadline (nothing pending).
    pub fn timeoutMs(self: Bus) !?i32 {
        var deadline_us: u64 = 0;
        _ = try check(c.sd_bus_get_timeout(self.handle, &deadline_us));
        if (deadline_us == std.math.maxInt(u64)) return null;
        return millisecondsUntil(deadline_us, monotonicNowUs());
    }

    /// Handles everything the bus has ready: incoming messages, replies,
    /// timeouts. Call it when `fd` is readable or `timeoutMs` has passed.
    pub fn process(self: Bus) !void {
        while (try check(c.sd_bus_process(self.handle, null)) > 0) {}
    }

    /// Our unique name on the bus, like `:1.42`.
    pub fn uniqueName(self: Bus) ![:0]const u8 {
        var name: [*c]const u8 = null;
        _ = try check(c.sd_bus_get_unique_name(self.handle, &name));
        return std.mem.span(name);
    }

    /// Asks for the well-known `name`. Does not queue: if someone else owns
    /// it, the answer is `.taken`.
    pub fn requestName(self: Bus, name: [:0]const u8) !NameRequest {
        const return_code = c.sd_bus_request_name(self.handle, name.ptr, 0);
        if (return_code == -c.EEXIST) return .taken;
        if (return_code == -c.EALREADY) return .owned;
        _ = try check(return_code);
        return .owned;
    }

    /// Gives up the well-known `name`.
    pub fn releaseName(self: Bus, name: [:0]const u8) !void {
        _ = try check(c.sd_bus_release_name(self.handle, name.ptr));
    }

    /// Starts a method call; append its arguments, then pass it to `call`,
    /// `callbacks.callAsync` or `send`. The caller unrefs it.
    pub fn newMethodCall(
        self: Bus,
        destination: ?[:0]const u8,
        object_path: [:0]const u8,
        interface: [:0]const u8,
        member: [:0]const u8,
    ) !Message {
        var handle: ?*c.sd_bus_message = null;
        const destination_ptr: [*c]const u8 = if (destination) |name| name.ptr else null;
        _ = try check(c.sd_bus_message_new_method_call(
            self.handle,
            &handle,
            destination_ptr,
            object_path.ptr,
            interface.ptr,
            member.ptr,
        ));
        return .{ .handle = handle.? };
    }

    /// Starts a signal; append its arguments, then `send` it. The caller
    /// unrefs it.
    pub fn newSignal(
        self: Bus,
        object_path: [:0]const u8,
        interface: [:0]const u8,
        member: [:0]const u8,
    ) !Message {
        var handle: ?*c.sd_bus_message = null;
        _ = try check(c.sd_bus_message_new_signal(self.handle, &handle, object_path.ptr, interface.ptr, member.ptr));
        return .{ .handle = handle.? };
    }

    /// Queues `message` for sending without waiting for a reply.
    pub fn send(self: Bus, message: Message) !void {
        _ = try check(c.sd_bus_send(self.handle, message.handle, null));
    }

    /// Sends a method call and waits up to `call_timeout_us` for its reply,
    /// which the caller unrefs. An error reply fails with
    /// `error.CallFailed`.
    pub fn call(self: Bus, message: Message) !Message {
        var bus_error: c.sd_bus_error = .{};
        defer c.sd_bus_error_free(&bus_error);
        var reply: ?*c.sd_bus_message = null;
        const return_code = c.sd_bus_call(self.handle, message.handle, call_timeout_us, &bus_error, &reply);
        if (return_code < 0) {
            // Debug only: the caller decides whether a failed call matters.
            if (bus_error.name != null) log.debug("call failed: {s}", .{std.mem.span(bus_error.name)});
            return error.CallFailed;
        }
        return .{ .handle = reply.? };
    }
};

fn monotonicNowUs() u64 {
    var now: c.struct_timespec = undefined;
    _ = c.clock_gettime(c.CLOCK_MONOTONIC, &now);
    return @as(u64, @intCast(now.tv_sec)) * std.time.us_per_s + @as(u64, @intCast(now.tv_nsec)) / std.time.ns_per_us;
}

// Rounds up, so polling never wakes just before the deadline and spins.
fn millisecondsUntil(deadline_us: u64, now_us: u64) i32 {
    if (deadline_us <= now_us) return 0;
    const wait_ms = std.math.divCeil(u64, deadline_us - now_us, std.time.us_per_ms) catch unreachable;
    return @intCast(@min(wait_ms, std.math.maxInt(i32)));
}

const TestBus = @import("test_bus.zig").TestBus;

test "millisecondsUntil rounds up and never goes negative" {
    try std.testing.expectEqual(@as(i32, 0), millisecondsUntil(5, 10));
    try std.testing.expectEqual(@as(i32, 1), millisecondsUntil(1001, 1000));
    try std.testing.expectEqual(@as(i32, 2), millisecondsUntil(3000, 1000));
}

test "a method call on a private bus gets the daemon's id" {
    var test_bus: TestBus = undefined;
    try test_bus.start(std.testing.io);
    defer test_bus.stop(std.testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();

    const request = try bus.newMethodCall("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetId");
    defer request.unref();
    const reply = try bus.call(request);
    defer reply.unref();
    const id = try reply.readString();
    // The daemon's id is a 128-bit value written as 32 hex digits.
    try std.testing.expectEqual(@as(usize, 32), id.len);
    try std.testing.expect((try bus.uniqueName())[0] == ':');
    try std.testing.expect(try bus.fd() >= 0);
}

test "a well-known name can be owned by one connection only" {
    var test_bus: TestBus = undefined;
    try test_bus.start(std.testing.io);
    defer test_bus.stop(std.testing.io);
    const first = try Bus.openAddress(test_bus.address());
    defer first.close();
    const second = try Bus.openAddress(test_bus.address());
    defer second.close();

    try std.testing.expectEqual(NameRequest.owned, try first.requestName("org.ryoku.Test"));
    try std.testing.expectEqual(NameRequest.owned, try first.requestName("org.ryoku.Test"));
    try std.testing.expectEqual(NameRequest.taken, try second.requestName("org.ryoku.Test"));
    try first.releaseName("org.ryoku.Test");
    try std.testing.expectEqual(NameRequest.owned, try second.requestName("org.ryoku.Test"));
}

test "a failing call reports an error" {
    var test_bus: TestBus = undefined;
    try test_bus.start(std.testing.io);
    defer test_bus.stop(std.testing.io);
    const bus = try Bus.openAddress(test_bus.address());
    defer bus.close();

    const request = try bus.newMethodCall("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NoSuchMethod");
    defer request.unref();
    try std.testing.expectError(error.CallFailed, bus.call(request));
}
