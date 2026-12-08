// SPDX-License-Identifier: GPL-3.0-or-later
//! `key-probe`: shows a small overlay surface that takes the keyboard and
//! logs every key event the shell's keyboard wrapper produces, for checking
//! keyboard input headless (with `wtype`). Usage: key-probe <seconds>.
//! When the time is up it logs `key-probe: typed "<text>"` and
//! `key-probe: repeats <count>`, then exits.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const shell = @import("shell");
const Connection = shell.Connection;
const LayerSurface = shell.layer_surface.LayerSurface;
const ShmBuffer = shell.shm_buffer.ShmBuffer;
const Keyboard = shell.keyboard.Keyboard;
const KeyEvent = shell.keyboard.KeyEvent;
const KeyRepeat = shell.key_repeat.KeyRepeat;

const usage_text = "Usage: key-probe <seconds>\n";
const usage_status = 2;
const surface_width = 200;
const surface_height = 100;
/// A plain grey, so a screenshot shows where the probe is.
const surface_colour: shell.Rgb = .{ .red = 0x60, .green = 0x60, .blue = 0x60 };
/// Longest typed text kept; the checks type a few words.
const typed_capacity = 256;
const display_index = 0;
const repeat_index = 1;

/// What the probe saw, reported when it exits.
const Record = struct {
    typed: [typed_capacity]u8 = undefined,
    typed_len: usize = 0,
    repeats: u32 = 0,

    fn append(self: *Record, text: []const u8) void {
        const room = typed_capacity - self.typed_len;
        const length = @min(room, text.len);
        @memcpy(self.typed[self.typed_len..][0..length], text[0..length]);
        self.typed_len += length;
    }
};

/// Shows the probe surface and logs keys until the given seconds pass.
pub fn main(init: std.process.Init) !u8 {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) {
        try std.Io.File.stderr().writeStreamingAll(init.io, usage_text);
        return usage_status;
    }
    const seconds = try std.fmt.parseInt(u32, args[1], 10);
    const allocator = init.gpa;

    const connection = try Connection.open(allocator);
    defer connection.close();
    const surface = try LayerSurface.create(allocator, connection, 0, .{
        .namespace = "ryoku-key-probe",
        .width = surface_width,
        .height = surface_height,
        .exclusive_zone = 0,
        .anchors = .{},
        .layer = .overlay,
        .keyboard = .exclusive,
    });
    defer surface.destroy();
    // The keyboard repeats held keys with this timer; it is closed after the
    // keyboard, which uses it until `destroy`.
    var repeat = try KeyRepeat.open();
    defer repeat.close();
    const keyboard = try Keyboard.create(allocator, connection, &repeat);
    defer keyboard.destroy();

    var record: Record = .{};
    var buffer: ?*ShmBuffer = null;
    defer if (buffer) |shown| shown.destroy();

    const deadline_ms = nowMs() + @as(i64, seconds) * std.time.ms_per_s;
    while (nowMs() < deadline_ms) {
        try connection.dispatchPending();
        if (surface.needs_draw) buffer = try draw(allocator, connection, surface, buffer);
        drainKeys(keyboard, &record);
        try waitForEvents(connection, keyboard, &repeat, deadline_ms - nowMs());
    }
    std.log.info("key-probe: typed \"{s}\"", .{record.typed[0..record.typed_len]});
    std.log.info("key-probe: repeats {d}", .{record.repeats});
    return 0;
}

// Fills the surface grey once it is configured; the compositor maps it only
// with a buffer, and gives keyboard focus only to a mapped surface.
fn draw(
    allocator: std.mem.Allocator,
    connection: *Connection,
    surface: *LayerSurface,
    old_buffer: ?*ShmBuffer,
) !?*ShmBuffer {
    if (old_buffer) |shown| shown.destroy();
    const size = surface.size() orelse return null;
    const buffer = try ShmBuffer.create(allocator, connection, size.width, size.height, .solid);
    buffer.canvas().fill(surface_colour);
    try surface.present(buffer);
    return buffer;
}

fn drainKeys(keyboard: *Keyboard, record: *Record) void {
    while (keyboard.nextEvent()) |event| {
        switch (event) {
            .enter => std.log.info("key-probe: focus in", .{}),
            .leave => std.log.info("key-probe: focus out", .{}),
            .key => |key| logKey(key, record),
        }
    }
}

fn logKey(key: KeyEvent.Key, record: *Record) void {
    const text = key.text.slice();
    std.log.info("key-probe: {s} symbol 0x{x} text \"{s}\" ctrl {} shift {}", .{
        @tagName(key.state), key.symbol, text, key.modifiers.ctrl, key.modifiers.shift,
    });
    if (key.state == .repeated) record.repeats += 1;
    if (key.state != .released) record.append(text);
}

// Waits for the compositor or the repeat timer, at most `timeout_ms`.
fn waitForEvents(connection: *Connection, keyboard: *Keyboard, repeat: *const KeyRepeat, timeout_ms: i64) !void {
    if (!connection.prepareRead()) return;
    var poll_fds = [_]posix.pollfd{
        .{ .fd = connection.fd(), .events = posix.POLL.IN, .revents = 0 },
        .{ .fd = repeat.fd(), .events = posix.POLL.IN, .revents = 0 },
    };
    connection.flush() catch |err| {
        connection.cancelRead();
        return err;
    };
    const timeout: i32 = @intCast(std.math.clamp(timeout_ms, 0, std.math.maxInt(i32)));
    _ = posix.poll(&poll_fds, timeout) catch |err| {
        connection.cancelRead();
        return err;
    };
    if (poll_fds[display_index].revents != 0) {
        try connection.readEvents();
    } else {
        connection.cancelRead();
    }
    if (poll_fds[repeat_index].revents != 0) keyboard.handleRepeatTimer();
}

fn nowMs() i64 {
    var now: linux.timespec = undefined;
    _ = linux.clock_gettime(.MONOTONIC, &now);
    return @as(i64, now.sec) * std.time.ms_per_s + @divFloor(now.nsec, std.time.ns_per_ms);
}
