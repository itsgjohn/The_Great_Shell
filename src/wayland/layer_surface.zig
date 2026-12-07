// SPDX-License-Identifier: GPL-3.0-or-later
//! A surface placed by wlr-layer-shell: stuck to the edges of one monitor,
//! outside the normal windows, as bars and panels are.

const std = @import("std");
const c = @import("wayland_c");
const Connection = @import("connection.zig").Connection;
const ShmBuffer = @import("shm_buffer.zig").ShmBuffer;
const SurfaceId = @import("pointer.zig").SurfaceId;
const FrameCallback = @import("frame_callback.zig").FrameCallback;

/// Which edges of the monitor a surface sticks to.
pub const Anchors = struct {
    top: bool = false,
    bottom: bool = false,
    left: bool = false,
    right: bool = false,
};

/// How a surface stacks against windows: `background` is the lowest, for
/// the wallpaper, `bottom` is under normal windows but above the wallpaper
/// (the desktop clock), `top` is above normal windows, `overlay` also above
/// fullscreen ones (notifications).
pub const Layer = enum { background, bottom, top, overlay };

/// Space in pixels between the surface and the edges it is anchored to.
pub const Margins = struct {
    top: i32 = 0,
    bottom: i32 = 0,
    left: i32 = 0,
    right: i32 = 0,
};

/// Whether a surface takes keyboard input: `none` never, `exclusive` takes
/// all keys while it is shown (a launcher on the overlay layer).
pub const Keyboard = enum { none, exclusive };

/// What a new layer surface asks the compositor for.
pub const Options = struct {
    /// Names the kind of surface, so compositor rules can match it.
    namespace: [:0]const u8,
    /// Height in pixels.
    height: u32,
    /// Width in pixels. 0 means whatever the compositor gives between the
    /// left and right anchors, so both of those must then be set.
    width: u32 = 0,
    /// Pixels from the anchored edge that windows must leave free. 0 keeps
    /// the surface clear of other surfaces' zones, such as the bar's.
    exclusive_zone: i32,
    anchors: Anchors,
    margins: Margins = .{},
    layer: Layer = .top,
    keyboard: Keyboard = .none,
    /// True gives the surface an empty input region, so pointer clicks go to
    /// whatever is below it (the on-screen display).
    click_through: bool = false,
};

/// A size in pixels.
pub const Size = struct {
    width: u32,
    height: u32,
};

/// One layer surface. Callers may read `needs_draw` and `closed`; the other
/// fields belong to this file.
pub const LayerSurface = struct {
    allocator: std.mem.Allocator,
    surface: ?*c.struct_wl_surface = null,
    layer_surface: ?*c.struct_zwlr_layer_surface_v1 = null,
    configured_size: ?Size = null,
    /// Set by each configure from the compositor, cleared by `present`.
    needs_draw: bool = false,
    /// Set when the compositor has removed the surface, for example because
    /// its monitor went away. The owner should then call `destroy`.
    closed: bool = false,
    /// The frame request of an animation, if one is pending or answered.
    frame: FrameCallback = .{},

    /// Creates a surface on the monitor at `output_index`. It cannot be drawn
    /// on until `isConfigured` is true, after events have been dispatched. The
    /// caller frees it with `destroy`, before closing `connection`.
    pub fn create(
        allocator: std.mem.Allocator,
        connection: *const Connection,
        output_index: usize,
        options: Options,
    ) !*LayerSurface {
        // On the heap because the surface listener keeps a pointer to it.
        const self = try allocator.create(LayerSurface);
        self.* = .{ .allocator = allocator };
        errdefer self.destroy();

        try self.createProxies(connection, output_index, options);
        self.requestPlacement(connection, options);
        return self;
    }

    /// Removes the surface from the screen and frees it.
    pub fn destroy(self: *LayerSurface) void {
        // Its listener points into this struct, which is about to be freed.
        self.frame.cancel();
        // The role object has to go before the surface it was given to.
        if (self.layer_surface) |layer_surface| c.zwlr_layer_surface_v1_destroy(layer_surface);
        if (self.surface) |surface| c.wl_surface_destroy(surface);
        self.allocator.destroy(self);
    }

    /// Returns the id that pointer events use for this surface.
    pub fn id(self: *const LayerSurface) SurfaceId {
        return @fromBackingInt(@intCast(@intFromPtr(self.surface)));
    }

    /// Returns whether the compositor has said how big the surface is.
    pub fn isConfigured(self: *const LayerSurface) bool {
        return self.configured_size != null;
    }

    /// Returns the size from the latest configure, or null before the first.
    pub fn size(self: *const LayerSurface) ?Size {
        return self.configured_size;
    }

    /// Asks the compositor to say when to draw the next frame; the answer
    /// sets `frameReady`. Call before `present`, whose commit sends it.
    pub fn requestFrame(self: *LayerSurface) !void {
        try self.frame.request(self.surface.?);
    }

    /// True when a requested frame is due; `present` clears it.
    pub fn frameReady(self: *const LayerSurface) bool {
        return self.frame.ready;
    }

    /// Asks for a new size. The compositor answers with a configure; until
    /// then `size` still gives the old one.
    pub fn requestSize(self: *LayerSurface, width: u32, height: u32) void {
        c.zwlr_layer_surface_v1_set_size(self.layer_surface, width, height);
        c.wl_surface_commit(self.surface);
    }

    /// Lets only the rectangle at `x`, `y` take the pointer; clicks on the
    /// rest of the surface pass to whatever is below. Applies with the next
    /// `present`.
    pub fn setInputRect(self: *LayerSurface, connection: *const Connection, x: i32, y: i32, width: u32, height: u32) void {
        const region = c.wl_compositor_create_region(connection.compositorProxy()) orelse return;
        c.wl_region_add(region, x, y, @intCast(width), @intCast(height));
        c.wl_surface_set_input_region(self.surface, region);
        c.wl_region_destroy(region);
    }

    /// Shows `buffer` on the surface. The surface must be configured, because
    /// the protocol forbids attaching a buffer before that.
    pub fn present(self: *LayerSurface, buffer: *ShmBuffer) !void {
        if (!self.isConfigured()) return error.SurfaceNotConfigured;

        c.wl_surface_attach(self.surface, buffer.proxy, 0, 0);
        c.wl_surface_damage_buffer(self.surface, 0, 0, @intCast(buffer.width), @intCast(buffer.height));
        c.wl_surface_commit(self.surface);
        buffer.busy = true;
        self.needs_draw = false;
        self.frame.ready = false;
    }

    fn createProxies(
        self: *LayerSurface,
        connection: *const Connection,
        output_index: usize,
        options: Options,
    ) !void {
        const output = try connection.outputProxy(output_index);
        self.surface = c.wl_compositor_create_surface(connection.compositorProxy()) orelse
            return error.OutOfMemory;
        self.layer_surface = c.zwlr_layer_shell_v1_get_layer_surface(
            connection.layerShellProxy(),
            self.surface,
            output,
            layerValue(options.layer),
            options.namespace.ptr,
        ) orelse return error.OutOfMemory;

        if (c.zwlr_layer_surface_v1_add_listener(self.layer_surface, &surface_listener, self) != 0) {
            return error.LayerSurfaceListenerFailed;
        }
    }

    fn requestPlacement(self: *LayerSurface, connection: *const Connection, options: Options) void {
        // A width of 0 means "as wide as the left and right anchors allow".
        c.zwlr_layer_surface_v1_set_size(self.layer_surface, options.width, options.height);
        c.zwlr_layer_surface_v1_set_anchor(self.layer_surface, anchorBits(options.anchors));
        const margins = options.margins;
        c.zwlr_layer_surface_v1_set_margin(self.layer_surface, margins.top, margins.right, margins.bottom, margins.left);
        c.zwlr_layer_surface_v1_set_exclusive_zone(self.layer_surface, options.exclusive_zone);
        c.zwlr_layer_surface_v1_set_keyboard_interactivity(self.layer_surface, keyboardValue(options.keyboard));
        if (options.click_through) self.makeClickThrough(connection);
        // The protocol wants one commit without a buffer; the compositor
        // answers it with the first configure.
        c.wl_surface_commit(self.surface);
    }

    // An input region with no rectangles takes no pointer events. Without a
    // region object the surface simply keeps its default (whole) region.
    fn makeClickThrough(self: *LayerSurface, connection: *const Connection) void {
        const region = c.wl_compositor_create_region(connection.compositorProxy()) orelse return;
        c.wl_surface_set_input_region(self.surface, region);
        c.wl_region_destroy(region);
    }
};

// Packs the anchors into the protocol's bit field.
fn anchorBits(anchors: Anchors) u32 {
    var bits: u32 = 0;
    if (anchors.top) bits |= c.ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP;
    if (anchors.bottom) bits |= c.ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM;
    if (anchors.left) bits |= c.ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT;
    if (anchors.right) bits |= c.ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT;
    return bits;
}

fn layerValue(layer: Layer) u32 {
    return switch (layer) {
        .background => c.ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND,
        .bottom => c.ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM,
        .top => c.ZWLR_LAYER_SHELL_V1_LAYER_TOP,
        .overlay => c.ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY,
    };
}

fn keyboardValue(keyboard: Keyboard) u32 {
    return switch (keyboard) {
        .none => c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_NONE,
        .exclusive => c.ZWLR_LAYER_SURFACE_V1_KEYBOARD_INTERACTIVITY_EXCLUSIVE,
    };
}

// libwayland keeps a pointer to this, so it must outlive every surface.
const surface_listener: c.struct_zwlr_layer_surface_v1_listener = .{
    .configure = handleConfigure,
    .closed = handleClosed,
};

fn handleConfigure(
    data: ?*anyopaque,
    layer_surface: ?*c.struct_zwlr_layer_surface_v1,
    serial: u32,
    width: u32,
    height: u32,
) callconv(.c) void {
    const self: *LayerSurface = @ptrCast(@alignCast(data.?));
    c.zwlr_layer_surface_v1_ack_configure(layer_surface, serial);
    self.configured_size = .{ .width = width, .height = height };
    self.needs_draw = true;
}

fn handleClosed(data: ?*anyopaque, _: ?*c.struct_zwlr_layer_surface_v1) callconv(.c) void {
    const self: *LayerSurface = @ptrCast(@alignCast(data.?));
    self.closed = true;
}

test "no anchors set no bits" {
    try std.testing.expectEqual(@as(u32, 0), anchorBits(.{}));
}

test "each anchor sets its protocol bit" {
    try std.testing.expectEqual(@as(u32, 1), anchorBits(.{ .top = true }));
    try std.testing.expectEqual(@as(u32, 4), anchorBits(.{ .left = true }));
    try std.testing.expectEqual(@as(u32, 8), anchorBits(.{ .right = true }));
}

test "the bottom anchor sets its protocol bit" {
    try std.testing.expectEqual(@as(u32, 2), anchorBits(.{ .bottom = true }));
    try std.testing.expectEqual(@as(u32, 14), anchorBits(.{ .bottom = true, .left = true, .right = true }));
}

test "a bar is anchored to the top and both sides" {
    try std.testing.expectEqual(@as(u32, 13), anchorBits(.{ .top = true, .left = true, .right = true }));
}

// Creating a surface needs a compositor, so this only makes sure that the code
// compiles; the headless rig checks that it works.
test {
    std.testing.refAllDecls(LayerSurface);
}
