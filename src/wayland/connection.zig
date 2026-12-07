// SPDX-License-Identifier: GPL-3.0-or-later
//! The shell's connection to the Wayland compositor and the globals bound on
//! it. Raw C pointers from `wayland_c` stay inside this folder.

const std = @import("std");
const c = @import("wayland_c");
const globals = @import("globals.zig");
const output_events = @import("output_listener.zig");
const pointer_module = @import("pointer.zig");
const Pointer = pointer_module.Pointer;

/// Longest output name kept; longer ones are cut. Real names such as `DP-1`
/// or `HEADLESS-1` are far shorter.
const output_name_capacity = 64;

/// One monitor, as the compositor advertises it.
const Output = struct {
    proxy: *c.struct_wl_output,
    /// The registry's number for this global, used to match its removal.
    name: u32,
    /// The connector name (for example `DP-1`) from the `name` event, which
    /// version 4 outputs send; empty until it arrives.
    label: [output_name_capacity]u8 = undefined,
    label_len: usize = 0,
};

/// A global the compositor offers that is bound only when needed.
pub const AdvertisedGlobal = struct { name: u32, version: u32 };

/// An open connection. Its fields belong to this file; callers use the methods.
pub const Connection = struct {
    allocator: std.mem.Allocator,
    display: ?*c.struct_wl_display = null,
    registry: ?*c.struct_wl_registry = null,
    compositor: ?*c.struct_wl_compositor = null,
    shm: ?*c.struct_wl_shm = null,
    layer_shell: ?*c.struct_zwlr_layer_shell_v1 = null,
    /// Null when the compositor cannot lock the session; the lock screen
    /// then refuses to start.
    session_lock_manager: ?*c.struct_ext_session_lock_manager_v1 = null,
    /// Null when the compositor cannot inhibit idling; the control centre
    /// then hides its idle inhibit toggle.
    idle_inhibit_manager: ?*c.struct_zwp_idle_inhibit_manager_v1 = null,
    /// The data-control managers on offer, bound by `data_control.zig` only
    /// while the clipboard history is on.
    ext_data_control: ?AdvertisedGlobal = null,
    wlr_data_control: ?AdvertisedGlobal = null,
    /// The foreign toplevel manager on offer, bound by `foreign_toplevel.zig`
    /// only while the dock is on.
    foreign_toplevel: ?AdvertisedGlobal = null,
    /// The capture managers on offer, bound by `screen_capture.zig` only
    /// for the length of one screenshot.
    output_capture_source: ?AdvertisedGlobal = null,
    image_copy_capture: ?AdvertisedGlobal = null,
    screencopy: ?AdvertisedGlobal = null,
    /// Null when the compositor has no seat; then nothing is clickable.
    pointer: ?*Pointer = null,
    outputs: std.ArrayList(Output) = .empty,
    /// C callbacks cannot return errors, so `open` checks this afterwards.
    ran_out_of_memory: bool = false,

    /// Connects to the compositor named by the environment and binds the
    /// globals. The caller frees the result with `close`.
    pub fn open(allocator: std.mem.Allocator) !*Connection {
        // On the heap because the registry listener keeps a pointer to it.
        const self = try allocator.create(Connection);
        self.* = .{ .allocator = allocator };
        errdefer self.close();

        try self.connectAndBind();
        try self.checkRequiredGlobals();
        return self;
    }

    /// Releases every bound global, disconnects and frees the connection.
    pub fn close(self: *Connection) void {
        if (self.pointer) |pointer| pointer.destroy();
        for (self.outputs.items) |output| destroyOutput(output);
        self.outputs.deinit(self.allocator);
        if (self.layer_shell) |layer_shell| destroyLayerShell(layer_shell);
        if (self.session_lock_manager) |manager| c.ext_session_lock_manager_v1_destroy(manager);
        if (self.idle_inhibit_manager) |manager| c.zwp_idle_inhibit_manager_v1_destroy(manager);
        if (self.shm) |shm| c.wl_shm_destroy(shm);
        if (self.compositor) |compositor| c.wl_compositor_destroy(compositor);
        if (self.registry) |registry| c.wl_registry_destroy(registry);
        if (self.display) |display| c.wl_display_disconnect(display);
        self.allocator.destroy(self);
    }

    /// Returns how many monitors are connected.
    pub fn outputCount(self: *const Connection) usize {
        return self.outputs.items.len;
    }

    /// Returns the name of the monitor at `index` (for example `DP-1`), or null
    /// when the index is out of range or the compositor sent no name yet.
    /// The slice is valid until the next dispatch.
    pub fn outputName(self: *const Connection, index: usize) ?[]const u8 {
        if (index >= self.outputs.items.len) return null;
        const output = &self.outputs.items[index];
        if (output.label_len == 0) return null;
        return output.label[0..output.label_len];
    }

    /// Returns the registry's number for the monitor at `index`, which stays
    /// the same while that monitor is connected, or null when out of range.
    pub fn outputGlobalName(self: *const Connection, index: usize) ?u32 {
        if (index >= self.outputs.items.len) return null;
        return self.outputs.items[index].name;
    }

    /// Returns the oldest pointer event not yet handled, or null.
    pub fn nextPointerEvent(self: *const Connection) ?pointer_module.PointerEvent {
        const pointer = self.pointer orelse return null;
        return pointer.nextEvent();
    }

    /// Returns the layer-shell version that was bound.
    pub fn layerShellVersion(self: *const Connection) u32 {
        // `open` fails without a layer shell, so it is always there.
        return c.zwlr_layer_shell_v1_get_version(self.layer_shell.?);
    }

    /// Returns the socket to the compositor, for waiting on its events.
    pub fn fd(self: *const Connection) std.posix.fd_t {
        return c.wl_display_get_fd(self.display);
    }

    /// Sends the queued requests. A full socket is not an error: what is left
    /// goes out with a later flush.
    pub fn flush(self: *Connection) !void {
        if (c.wl_display_flush(self.display) >= 0) return;
        if (std.c._errno().* == @backingInt(std.c.E.AGAIN)) return;
        return error.DisplayFlushFailed;
    }

    /// Runs the listeners for events that have already been read.
    pub fn dispatchPending(self: *Connection) !void {
        if (c.wl_display_dispatch_pending(self.display) < 0) return error.DispatchFailed;
        if (self.ran_out_of_memory) return error.OutOfMemory;
    }

    /// Announces that the caller is about to wait for the socket. Returns false
    /// while read events still await `dispatchPending`. After true, call
    /// exactly one of `readEvents` and `cancelRead`.
    pub fn prepareRead(self: *Connection) bool {
        return c.wl_display_prepare_read(self.display) == 0;
    }

    /// Reads what the compositor sent, for `dispatchPending` to handle.
    pub fn readEvents(self: *Connection) !void {
        if (c.wl_display_read_events(self.display) < 0) return error.DisplayReadFailed;
    }

    /// Withdraws a `prepareRead` without reading anything.
    pub fn cancelRead(self: *Connection) void {
        c.wl_display_cancel_read(self.display);
    }

    /// Sends the queued requests and waits until the compositor has handled
    /// them, running the listeners for everything it answered.
    pub fn roundtrip(self: *Connection) !void {
        if (c.wl_display_roundtrip(self.display) < 0) return error.RoundtripFailed;
        if (self.ran_out_of_memory) return error.OutOfMemory;
    }

    /// For the wrapper files in this folder only, as it returns a C pointer.
    /// Null when the compositor cannot lock the session.
    pub fn sessionLockManagerProxy(self: *const Connection) ?*c.struct_ext_session_lock_manager_v1 {
        return self.session_lock_manager;
    }

    /// For the wrapper files in this folder only, as it returns a C pointer.
    /// Null when the compositor cannot inhibit idling.
    pub fn idleInhibitManagerProxy(self: *const Connection) ?*c.struct_zwp_idle_inhibit_manager_v1 {
        return self.idle_inhibit_manager;
    }

    /// For the wrapper files in this folder only, as it returns a C pointer.
    pub fn displayProxy(self: *const Connection) *c.struct_wl_display {
        // `open` fails without it, so it is always there.
        return self.display.?;
    }

    /// For the wrapper files in this folder only, as it returns a C pointer.
    pub fn registryProxy(self: *const Connection) *c.struct_wl_registry {
        // `open` fails without it, so it is always there.
        return self.registry.?;
    }

    /// For the wrapper files in this folder only: the owner of the seat, or
    /// null when the compositor has no seat.
    pub fn seatOwner(self: *const Connection) ?*Pointer {
        return self.pointer;
    }

    /// For the wrapper files in this folder only, as it returns a C pointer.
    pub fn compositorProxy(self: *const Connection) *c.struct_wl_compositor {
        // `open` fails without it, so it is always there.
        return self.compositor.?;
    }

    /// For the wrapper files in this folder only, as it returns a C pointer.
    pub fn shmProxy(self: *const Connection) *c.struct_wl_shm {
        // `open` fails without it, so it is always there.
        return self.shm.?;
    }

    /// For the wrapper files in this folder only, as it returns a C pointer.
    pub fn layerShellProxy(self: *const Connection) *c.struct_zwlr_layer_shell_v1 {
        // `open` fails without it, so it is always there.
        return self.layer_shell.?;
    }

    /// For the wrapper files in this folder only, as it returns a C pointer.
    /// `index` counts from 0 up to `outputCount`.
    pub fn outputProxy(self: *const Connection, index: usize) !*c.struct_wl_output {
        if (index >= self.outputs.items.len) return error.NoSuchOutput;
        return self.outputs.items[index].proxy;
    }

    fn connectAndBind(self: *Connection) !void {
        self.display = c.wl_display_connect(null) orelse return error.NoWaylandDisplay;
        self.registry = c.wl_display_get_registry(self.display) orelse return error.NoRegistry;
        if (c.wl_registry_add_listener(self.registry, &registry_listener, self) != 0) {
            return error.RegistryListenerFailed;
        }
        // The first round trip lists every global and binds them; the second
        // delivers what the new objects announce, such as output names.
        try self.roundtrip();
        try self.roundtrip();
    }

    fn checkRequiredGlobals(self: *const Connection) !void {
        const compositor = self.compositor orelse return error.CompositorMissing;
        // Surfaces report what changed with a request that came in version 4.
        if (c.wl_compositor_get_version(compositor) < c.WL_SURFACE_DAMAGE_BUFFER_SINCE_VERSION) {
            return error.CompositorTooOld;
        }
        if (self.shm == null) return error.ShmMissing;
        if (self.layer_shell == null) return error.LayerShellMissing;
    }

    fn bindGlobal(self: *Connection, kind: globals.GlobalKind, name: u32, advertised: u32) void {
        switch (kind) {
            .compositor => if (self.compositor == null) {
                const proxy = self.bind(name, &c.wl_compositor_interface, advertised, globals.compositor_version);
                self.compositor = @ptrCast(proxy);
            },
            .shm => if (self.shm == null) {
                const proxy = self.bind(name, &c.wl_shm_interface, advertised, globals.shm_version);
                self.shm = @ptrCast(proxy);
            },
            .layer_shell => if (self.layer_shell == null) {
                const proxy = self.bind(name, &c.zwlr_layer_shell_v1_interface, advertised, globals.layer_shell_version);
                self.layer_shell = @ptrCast(proxy);
            },
            .session_lock_manager => if (self.session_lock_manager == null) {
                const proxy = self.bind(name, &c.ext_session_lock_manager_v1_interface, advertised, globals.session_lock_manager_version);
                self.session_lock_manager = @ptrCast(proxy);
            },
            .idle_inhibit_manager => if (self.idle_inhibit_manager == null) {
                const proxy = self.bind(name, &c.zwp_idle_inhibit_manager_v1_interface, advertised, globals.idle_inhibit_manager_version);
                self.idle_inhibit_manager = @ptrCast(proxy);
            },
            .ext_data_control_manager => self.ext_data_control = .{ .name = name, .version = advertised },
            .wlr_data_control_manager => self.wlr_data_control = .{ .name = name, .version = advertised },
            .foreign_toplevel_manager => self.foreign_toplevel = .{ .name = name, .version = advertised },
            .output_capture_source_manager => self.output_capture_source = .{ .name = name, .version = advertised },
            .image_copy_capture_manager => self.image_copy_capture = .{ .name = name, .version = advertised },
            .screencopy_manager => self.screencopy = .{ .name = name, .version = advertised },
            .output => self.addOutput(name, advertised),
            .seat => self.addSeat(name, advertised),
        }
    }

    // Returns null only if libwayland cannot allocate the new object.
    fn bind(
        self: *Connection,
        name: u32,
        interface: *const c.struct_wl_interface,
        advertised: u32,
        supported: u32,
    ) ?*anyopaque {
        const version = globals.bindVersion(advertised, supported);
        const proxy = c.wl_registry_bind(self.registry, name, interface, version);
        if (proxy == null) self.ran_out_of_memory = true;
        return proxy;
    }

    fn addOutput(self: *Connection, name: u32, advertised: u32) void {
        const proxy = self.bind(name, &c.wl_output_interface, advertised, globals.output_version) orelse return;
        const output: Output = .{ .proxy = @ptrCast(proxy), .name = name };
        // Before the first event can arrive; the proxy identifies the output.
        if (c.wl_output_add_listener(output.proxy, &output_events.output_listener, self) != 0) {
            destroyOutput(output);
            return;
        }
        self.outputs.append(self.allocator, output) catch {
            // Reported by `open`; the unlisted output must not leak meanwhile.
            destroyOutput(output);
            self.ran_out_of_memory = true;
        };
    }

    fn addSeat(self: *Connection, name: u32, advertised: u32) void {
        // One seat is enough: the shell has one pointer and one keyboard.
        if (self.pointer != null) return;
        const proxy = self.bind(name, &c.wl_seat_interface, advertised, globals.seat_version) orelse return;
        self.pointer = Pointer.create(self.allocator, @ptrCast(proxy)) catch {
            c.wl_proxy_destroy(@ptrCast(proxy));
            self.ran_out_of_memory = true;
            return;
        };
    }

    pub fn setOutputName(self: *Connection, proxy: ?*c.struct_wl_output, label: []const u8) void {
        for (self.outputs.items) |*output| {
            if (output.proxy != proxy) continue;
            const length = @min(label.len, output_name_capacity);
            @memcpy(output.label[0..length], label[0..length]);
            output.label_len = length;
            std.log.info("wayland: output {s}", .{output.label[0..length]});
            return;
        }
    }

    // Only outputs come and go while the shell runs, as monitors are unplugged.
    fn removeOutput(self: *Connection, name: u32) void {
        for (self.outputs.items, 0..) |output, index| {
            if (output.name != name) continue;
            destroyOutput(output);
            _ = self.outputs.orderedRemove(index);
            return;
        }
    }
};

// libwayland keeps a pointer to this, so it must outlive every connection.
const registry_listener: c.struct_wl_registry_listener = .{
    .global = handleGlobal,
    .global_remove = handleGlobalRemove,
};

fn handleGlobal(
    data: ?*anyopaque,
    _: ?*c.struct_wl_registry,
    name: u32,
    interface: [*c]const u8,
    version: u32,
) callconv(.c) void {
    const self: *Connection = @ptrCast(@alignCast(data.?));
    const kind = globals.kindForInterface(std.mem.span(interface)) orelse return;
    self.bindGlobal(kind, name, version);
}

fn handleGlobalRemove(data: ?*anyopaque, _: ?*c.struct_wl_registry, name: u32) callconv(.c) void {
    const self: *Connection = @ptrCast(@alignCast(data.?));
    self.removeOutput(name);
}

// Older versions have no request for giving an object back, and sending one
// anyway is a protocol error. Those objects are only forgotten on our side.
fn destroyOutput(output: Output) void {
    if (c.wl_output_get_version(output.proxy) >= c.WL_OUTPUT_RELEASE_SINCE_VERSION) {
        c.wl_output_release(output.proxy);
    } else {
        c.wl_output_destroy(output.proxy);
    }
}

// See `destroyOutput`.
fn destroyLayerShell(layer_shell: *c.struct_zwlr_layer_shell_v1) void {
    if (c.zwlr_layer_shell_v1_get_version(layer_shell) >= c.ZWLR_LAYER_SHELL_V1_DESTROY_SINCE_VERSION) {
        c.zwlr_layer_shell_v1_destroy(layer_shell);
    } else {
        c.wl_proxy_destroy(@ptrCast(layer_shell));
    }
}

// Opening needs a compositor, so the headless rig checks it instead.
test {
    _ = globals;
    _ = output_events;
    _ = @import("shm_buffer.zig");
    _ = @import("layer_surface.zig");
    _ = pointer_module;
    _ = @import("buffer_pair.zig");
    _ = @import("keyboard.zig");
    _ = @import("session_lock.zig");
    _ = @import("lock_surface.zig");
    _ = @import("data_control.zig");
    _ = @import("foreign_toplevel.zig");
    _ = @import("idle_inhibitor.zig");
    _ = @import("screen_capture.zig");
}
