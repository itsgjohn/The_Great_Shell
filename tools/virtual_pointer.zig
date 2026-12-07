// SPDX-License-Identifier: GPL-3.0-or-later
//! `virtual-pointer`: moves the compositor's pointer and clicks the left
//! button, for the headless checks. Usage: virtual-pointer <x> <y> <output
//! width> <output height>.
//! With `--stdin <output width> <output height>` it keeps one pointer and
//! follows commands, one per line on stdin, until stdin closes:
//! `move <x> <y>`, `click [left|middle|right]`, `press`, `release`,
//! `scroll <amount>`.
//! The headless sway has no input device, so no seat
//! has a pointer until a client creates a virtual one; `wlrctl` does that too,
//! but its pointer lives for under a millisecond, which is too short for the
//! shell to bind it. This tool keeps its pointer for a few waits.

const std = @import("std");
const c = @import("virtual_pointer_c");

/// Time the shell needs to see the new pointer capability and bind it.
const bind_wait_ms = 500;
/// Time between the move and the click, and after the click.
const step_wait_ms = 300;
/// Linux input codes of the mouse buttons.
const left_button_code = 0x110;
const right_button_code = 0x111;
const middle_button_code = 0x112;
const usage_status = 2;
const failure_status = 1;
const usage_text =
    \\Usage: virtual-pointer <x> <y> <output width> <output height>
    \\       virtual-pointer --stdin <output width> <output height>
    \\
;
/// Longest command line understood in `--stdin` mode.
const line_capacity = 64;
const stdin_fd = 0;

/// Globals found in the registry.
const Globals = struct {
    manager: ?*c.struct_zwlr_virtual_pointer_manager_v1 = null,
    seat: ?*c.struct_wl_seat = null,
};

/// Creates a virtual pointer, then clicks once or follows stdin.
pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const follow_stdin = args.len == 4 and std.mem.eql(u8, args[1], "--stdin");
    if (args.len != 5 and !follow_stdin) {
        try std.Io.File.stderr().writeStreamingAll(init.io, usage_text);
        return usage_status;
    }
    const size_args = if (follow_stdin) args[2..4] else args[3..5];
    const size: Size = .{
        .width = try std.fmt.parseInt(u32, size_args[0], 10),
        .height = try std.fmt.parseInt(u32, size_args[1], 10),
    };

    const display = c.wl_display_connect(null) orelse return failure_status;
    defer c.wl_display_disconnect(display);
    const registry = c.wl_display_get_registry(display) orelse return failure_status;
    var globals: Globals = .{};
    _ = c.wl_registry_add_listener(registry, &registry_listener, &globals);
    if (c.wl_display_roundtrip(display) < 0) return failure_status;
    const manager = globals.manager orelse return failure_status;
    const pointer = c.zwlr_virtual_pointer_manager_v1_create_virtual_pointer(manager, globals.seat) orelse
        return failure_status;
    if (c.wl_display_roundtrip(display) < 0) return failure_status;
    const device: Device = .{ .display = display, .pointer = pointer, .size = size };
    defer device.destroy();

    try wait(init.io, bind_wait_ms);
    if (follow_stdin) {
        try followStdin(device);
        return 0;
    }
    device.move(try std.fmt.parseInt(u32, args[1], 10), try std.fmt.parseInt(u32, args[2], 10));
    try wait(init.io, step_wait_ms);
    device.button(left_button_code, c.WL_POINTER_BUTTON_STATE_PRESSED);
    device.button(left_button_code, c.WL_POINTER_BUTTON_STATE_RELEASED);
    try wait(init.io, step_wait_ms);
    return 0;
}

/// The output size absolute positions are measured against.
const Size = struct { width: u32, height: u32 };

/// The virtual pointer and the connection it lives on.
const Device = struct {
    display: *c.struct_wl_display,
    pointer: *c.struct_zwlr_virtual_pointer_v1,
    size: Size,

    fn move(self: Device, x: u32, y: u32) void {
        c.zwlr_virtual_pointer_v1_motion_absolute(self.pointer, 0, x, y, self.size.width, self.size.height);
        self.send();
    }

    fn button(self: Device, code: u32, state: u32) void {
        c.zwlr_virtual_pointer_v1_button(self.pointer, 0, code, state);
        self.send();
    }

    fn scroll(self: Device, amount: f64) void {
        c.zwlr_virtual_pointer_v1_axis(self.pointer, 0, c.WL_POINTER_AXIS_VERTICAL_SCROLL, c.wl_fixed_from_double(amount));
        self.send();
    }

    // Ends the group of events and waits until the compositor has them.
    fn send(self: Device) void {
        c.zwlr_virtual_pointer_v1_frame(self.pointer);
        _ = c.wl_display_roundtrip(self.display);
    }

    fn destroy(self: Device) void {
        c.zwlr_virtual_pointer_v1_destroy(self.pointer);
        _ = c.wl_display_roundtrip(self.display);
    }
};

// Runs commands from stdin until it closes; unknown lines are skipped.
fn followStdin(device: Device) !void {
    var buffer: [line_capacity]u8 = undefined;
    var len: usize = 0;
    while (true) {
        const count = try std.posix.read(stdin_fd, buffer[len..]);
        if (count == 0) return;
        len += count;
        var start: usize = 0;
        while (std.mem.indexOfScalarPos(u8, buffer[0..len], start, '\n')) |end| {
            runCommand(device, buffer[start..end]);
            start = end + 1;
        }
        const rest = len - start;
        std.mem.copyForwards(u8, buffer[0..rest], buffer[start..len]);
        // A line that fills the buffer without ending is garbage; drop it.
        len = if (rest == line_capacity) 0 else rest;
    }
}

fn runCommand(device: Device, line: []const u8) void {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    const command = words.next() orelse return;
    if (std.mem.eql(u8, command, "move")) {
        const x = std.fmt.parseInt(u32, words.next() orelse return, 10) catch return;
        const y = std.fmt.parseInt(u32, words.next() orelse return, 10) catch return;
        device.move(x, y);
    } else if (std.mem.eql(u8, command, "click")) {
        const code = buttonCode(words.next() orelse "left") orelse return;
        device.button(code, c.WL_POINTER_BUTTON_STATE_PRESSED);
        device.button(code, c.WL_POINTER_BUTTON_STATE_RELEASED);
    } else if (std.mem.eql(u8, command, "press")) {
        device.button(left_button_code, c.WL_POINTER_BUTTON_STATE_PRESSED);
    } else if (std.mem.eql(u8, command, "release")) {
        device.button(left_button_code, c.WL_POINTER_BUTTON_STATE_RELEASED);
    } else if (std.mem.eql(u8, command, "scroll")) {
        const amount = std.fmt.parseFloat(f64, words.next() orelse return) catch return;
        device.scroll(amount);
    }
}

// The input code of a button named on a `click` line, or null.
fn buttonCode(name: []const u8) ?u32 {
    if (std.mem.eql(u8, name, "left")) return left_button_code;
    if (std.mem.eql(u8, name, "middle")) return middle_button_code;
    if (std.mem.eql(u8, name, "right")) return right_button_code;
    return null;
}

fn wait(io: std.Io, milliseconds: i64) !void {
    try io.sleep(.fromMilliseconds(milliseconds), .awake);
}

const registry_listener: c.struct_wl_registry_listener = .{
    .global = handleGlobal,
    .global_remove = handleGlobalRemove,
};

fn handleGlobal(
    data: ?*anyopaque,
    registry: ?*c.struct_wl_registry,
    name: u32,
    interface: [*c]const u8,
    _: u32,
) callconv(.c) void {
    const globals: *Globals = @ptrCast(@alignCast(data.?));
    const interface_name = std.mem.span(interface);
    if (std.mem.eql(u8, interface_name, "wl_seat") and globals.seat == null) {
        const bound = c.wl_registry_bind(registry, name, &c.wl_seat_interface, 1);
        globals.seat = @ptrCast(bound);
    } else if (std.mem.eql(u8, interface_name, "zwlr_virtual_pointer_manager_v1")) {
        const bound = c.wl_registry_bind(registry, name, &c.zwlr_virtual_pointer_manager_v1_interface, 1);
        globals.manager = @ptrCast(bound);
    }
}

fn handleGlobalRemove(_: ?*anyopaque, _: ?*c.struct_wl_registry, _: u32) callconv(.c) void {}
