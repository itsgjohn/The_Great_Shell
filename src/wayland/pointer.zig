// SPDX-License-Identifier: GPL-3.0-or-later
//! The mouse pointer of the seat, turned into plain Zig events. libwayland
//! calls the listeners while events are dispatched; they queue events here and
//! the event loop drains the queue afterwards.

const std = @import("std");
const c = @import("wayland_c");
const event_queue = @import("event_queue.zig");
const Keyboard = @import("keyboard.zig").Keyboard;

/// Names a surface without exposing its C pointer. Two ids are equal when they
/// come from the same surface. The id of a destroyed surface may be reused.
pub const SurfaceId = enum(usize) { _ };

/// What the pointer did. Positions are in pixels from the surface's top left.
pub const PointerEvent = union(enum) {
    enter: Enter,
    leave: SurfaceId,
    motion: Position,
    button: Button,
    axis: Axis,

    /// The pointer came over `surface` at `position`.
    pub const Enter = struct { surface: SurfaceId, position: Position };
    /// A position on the surface the pointer is over.
    pub const Position = struct { x: f64, y: f64 };
    /// A button went down or up. `code` is a Linux input code such as 0x110.
    pub const Button = struct { pressed: bool, code: u32 };
    /// A scroll wheel or touchpad scrolled by `value` (positive is down or
    /// right), in the compositor's scroll units.
    pub const Axis = struct { orientation: Orientation, value: f64 };
    pub const Orientation = enum { vertical, horizontal };
};

/// Events kept between two drains. A burst longer than this loses its oldest
/// events, which is harmless for a bar that only reacts to clicks.
pub const queue_capacity = 64;

/// Fixed-size first-in first-out queue of pointer events.
pub const EventQueue = event_queue.EventQueue(PointerEvent, queue_capacity);

/// The seat and, while it has one, its pointer. Lives on the heap because the
/// listeners keep a pointer to it. The seat has a single listener, so this
/// struct also tells an open keyboard (see `keyboard.zig`) when the seat gains
/// or loses its keyboard.
pub const Pointer = struct {
    allocator: std.mem.Allocator,
    seat: *c.struct_wl_seat,
    pointer: ?*c.struct_wl_pointer = null,
    queue: EventQueue = .{},
    /// The seat's latest capability bits.
    capabilities: u32 = 0,
    /// The keyboard that is open, if any; it owns itself.
    keyboard: ?*Keyboard = null,

    /// Starts listening to `seat`; the pointer appears when the seat reports
    /// one. The caller frees the result with `destroy`, which also releases
    /// `seat`.
    pub fn create(allocator: std.mem.Allocator, seat: *c.struct_wl_seat) !*Pointer {
        const self = try allocator.create(Pointer);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .seat = seat };
        if (c.wl_seat_add_listener(seat, &seat_listener, self) != 0) return error.SeatListenerFailed;
        return self;
    }

    /// Releases the pointer and the seat, and frees the struct.
    pub fn destroy(self: *Pointer) void {
        self.releasePointer();
        // Older seats have no request for giving them back; see `releasePointer`.
        if (c.wl_seat_get_version(self.seat) >= c.WL_SEAT_RELEASE_SINCE_VERSION) {
            c.wl_seat_release(self.seat);
        } else {
            c.wl_seat_destroy(self.seat);
        }
        self.allocator.destroy(self);
    }

    /// Returns whether the seat currently has a keyboard. A headless
    /// compositor has none until a virtual keyboard appears.
    pub fn hasKeyboard(self: *const Pointer) bool {
        return self.capabilities & c.WL_SEAT_CAPABILITY_KEYBOARD != 0;
    }

    /// Returns the oldest event not yet handled, or null.
    pub fn nextEvent(self: *Pointer) ?PointerEvent {
        return self.queue.pop();
    }

    fn bindPointer(self: *Pointer) void {
        if (self.pointer != null) return;
        const pointer = c.wl_seat_get_pointer(self.seat) orelse return;
        if (c.wl_pointer_add_listener(pointer, &pointer_listener, self) != 0) {
            c.wl_pointer_destroy(pointer);
            return;
        }
        self.pointer = pointer;
        std.log.debug("wayland: pointer bound", .{});
    }

    fn releasePointer(self: *Pointer) void {
        const pointer = self.pointer orelse return;
        self.pointer = null;
        if (c.wl_pointer_get_version(pointer) >= c.WL_POINTER_RELEASE_SINCE_VERSION) {
            c.wl_pointer_release(pointer);
        } else {
            c.wl_pointer_destroy(pointer);
        }
    }
};

/// Turns a protocol 24.8 fixed-point number into pixels.
fn fixedToPixels(fixed: i32) f64 {
    const fraction_steps = 256.0;
    return @as(f64, @floatFromInt(fixed)) / fraction_steps;
}

fn surfaceId(surface: ?*c.struct_wl_surface) SurfaceId {
    return @fromBackingInt(@intCast(@intFromPtr(surface)));
}

// libwayland keeps pointers to these, so they must outlive every seat.
const seat_listener: c.struct_wl_seat_listener = .{
    .capabilities = handleCapabilities,
    .name = handleSeatName,
};

const pointer_listener: c.struct_wl_pointer_listener = .{
    .enter = handleEnter,
    .leave = handleLeave,
    .motion = handleMotion,
    .button = handleButton,
    .axis = handleAxis,
    .frame = handleFrame,
    .axis_source = handleAxisSource,
    .axis_stop = handleAxisStop,
    .axis_discrete = handleAxisDiscrete,
};

fn handleCapabilities(data: ?*anyopaque, _: ?*c.struct_wl_seat, capabilities: u32) callconv(.c) void {
    const self: *Pointer = @ptrCast(@alignCast(data.?));
    self.capabilities = capabilities;
    if (capabilities & c.WL_SEAT_CAPABILITY_POINTER != 0) {
        self.bindPointer();
    } else {
        self.releasePointer();
    }
    if (self.keyboard) |keyboard| keyboard.seatChanged(self.hasKeyboard());
}

fn handleSeatName(_: ?*anyopaque, _: ?*c.struct_wl_seat, _: [*c]const u8) callconv(.c) void {}

fn handleEnter(
    data: ?*anyopaque,
    _: ?*c.struct_wl_pointer,
    _: u32,
    surface: ?*c.struct_wl_surface,
    x: c.wl_fixed_t,
    y: c.wl_fixed_t,
) callconv(.c) void {
    const self: *Pointer = @ptrCast(@alignCast(data.?));
    const position: PointerEvent.Position = .{ .x = fixedToPixels(x), .y = fixedToPixels(y) };
    self.queue.push(.{ .enter = .{ .surface = surfaceId(surface), .position = position } });
}

fn handleLeave(data: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, surface: ?*c.struct_wl_surface) callconv(.c) void {
    const self: *Pointer = @ptrCast(@alignCast(data.?));
    self.queue.push(.{ .leave = surfaceId(surface) });
}

fn handleMotion(data: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, x: c.wl_fixed_t, y: c.wl_fixed_t) callconv(.c) void {
    const self: *Pointer = @ptrCast(@alignCast(data.?));
    self.queue.push(.{ .motion = .{ .x = fixedToPixels(x), .y = fixedToPixels(y) } });
}

fn handleButton(
    data: ?*anyopaque,
    _: ?*c.struct_wl_pointer,
    _: u32,
    _: u32,
    code: u32,
    state: u32,
) callconv(.c) void {
    const self: *Pointer = @ptrCast(@alignCast(data.?));
    self.queue.push(.{ .button = .{ .pressed = state == c.WL_POINTER_BUTTON_STATE_PRESSED, .code = code } });
}

fn handleAxis(data: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, axis: u32, value: c.wl_fixed_t) callconv(.c) void {
    const self: *Pointer = @ptrCast(@alignCast(data.?));
    const orientation: PointerEvent.Orientation = if (axis == c.WL_POINTER_AXIS_HORIZONTAL_SCROLL) .horizontal else .vertical;
    self.queue.push(.{ .axis = .{ .orientation = orientation, .value = fixedToPixels(value) } });
}

// Events are queued as they arrive, so the end of a group needs no work.
fn handleFrame(_: ?*anyopaque, _: ?*c.struct_wl_pointer) callconv(.c) void {}

fn handleAxisSource(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32) callconv(.c) void {}

fn handleAxisStop(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, _: u32) callconv(.c) void {}

fn handleAxisDiscrete(_: ?*anyopaque, _: ?*c.struct_wl_pointer, _: u32, _: i32) callconv(.c) void {}

test "fixed-point numbers have 8 fraction bits" {
    try std.testing.expectEqual(@as(f64, 1.5), fixedToPixels(384));
    try std.testing.expectEqual(@as(f64, -2.0), fixedToPixels(-512));
}
