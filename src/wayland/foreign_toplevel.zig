// SPDX-License-Identifier: GPL-3.0-or-later
//! The compositor's list of open windows, through
//! `wlr-foreign-toplevel-management`: each window's title, app id and state,
//! a flag when anything changed, and requests to activate or close one.
//! Bound only while the dock is on. Wlroots compositors (sway, Mango) offer
//! the protocol.

const std = @import("std");
const c = @import("wayland_c");
const Connection = @import("connection.zig").Connection;
const globals = @import("globals.zig");

const Manager = c.struct_zwlr_foreign_toplevel_manager_v1;
const HandleProxy = c.struct_zwlr_foreign_toplevel_handle_v1;

/// One open window. The fields are replaced as a whole when the compositor
/// sends `done`, so a reader never sees a half-updated window.
pub const Toplevel = struct {
    /// A number this wrapper hands out; stable while the window lives.
    id: u32,
    title: []const u8 = "",
    app_id: []const u8 = "",
    activated: bool = false,
    minimized: bool = false,
    maximized: bool = false,
    /// Larger means focused more recently; zero means never focused.
    last_active: u64 = 0,
};

/// The window list. Lives on the heap because the listeners keep pointers
/// to it. Free with `close`.
pub const ForeignToplevels = struct {
    /// A window: public part, its protocol object and the not yet committed text.
    const Handle = struct {
        owner: *ForeignToplevels,
        proxy: *HandleProxy,
        shown: Toplevel,
        pending: Toplevel,
    };

    allocator: std.mem.Allocator,
    connection: *const Connection,
    manager: *Manager,
    /// Windows that have sent their first `done`.
    ready: std.ArrayList(*Handle) = .empty,
    /// Windows announced but still being described.
    announced: std.ArrayList(*Handle) = .empty,
    next_id: u32 = 1,
    activation_counter: u64 = 0,
    changed: bool = false,
    finished: bool = false,

    /// Binds the manager. The windows arrive as events after this.
    pub fn open(allocator: std.mem.Allocator, connection: *Connection) !*ForeignToplevels {
        const global = connection.foreign_toplevel orelse return error.ForeignToplevelUnsupported;
        const version = globals.bindVersion(global.version, globals.foreign_toplevel_manager_version);
        const bound = c.wl_registry_bind(connection.registryProxy(), global.name, &c.zwlr_foreign_toplevel_manager_v1_interface, version) orelse return error.OutOfMemory;
        const manager: *Manager = @ptrCast(bound);
        errdefer c.zwlr_foreign_toplevel_manager_v1_destroy(manager);
        const self = try allocator.create(ForeignToplevels);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .connection = connection, .manager = manager };
        if (c.zwlr_foreign_toplevel_manager_v1_add_listener(manager, &manager_listener, self) != 0) return error.ListenerFailed;
        return self;
    }

    /// Destroys every window object and the manager, then frees `self`.
    pub fn close(self: *ForeignToplevels) void {
        if (!self.finished) c.zwlr_foreign_toplevel_manager_v1_stop(self.manager);
        for (self.ready.items) |handle| self.destroyHandle(handle);
        for (self.announced.items) |handle| self.destroyHandle(handle);
        self.ready.deinit(self.allocator);
        self.announced.deinit(self.allocator);
        c.zwlr_foreign_toplevel_manager_v1_destroy(self.manager);
        self.allocator.destroy(self);
    }

    /// How many windows are known.
    pub fn count(self: *const ForeignToplevels) usize {
        return self.ready.items.len;
    }

    /// The window at `index` (0 to `count` - 1), valid until the next dispatch.
    pub fn at(self: *const ForeignToplevels, index: usize) *const Toplevel {
        return &self.ready.items[index].shown;
    }

    /// True once after any window appeared, changed or went away.
    pub fn takeChanged(self: *ForeignToplevels) bool {
        const was_changed = self.changed;
        self.changed = false;
        return was_changed;
    }

    /// Asks the compositor to focus window `id` on the shell's seat.
    pub fn activate(self: *ForeignToplevels, id: u32) void {
        const handle = self.find(id) orelse return;
        const seat = self.connection.seatOwner() orelse return;
        c.zwlr_foreign_toplevel_handle_v1_activate(handle.proxy, seat.seat);
    }

    /// Asks window `id` to close (the app may refuse or ask first).
    pub fn closeWindow(self: *ForeignToplevels, id: u32) void {
        const handle = self.find(id) orelse return;
        c.zwlr_foreign_toplevel_handle_v1_close(handle.proxy);
    }

    fn find(self: *const ForeignToplevels, id: u32) ?*Handle {
        for (self.ready.items) |handle| {
            if (handle.shown.id == id) return handle;
        }
        return null;
    }

    fn addAnnounced(self: *ForeignToplevels, proxy: *HandleProxy) !void {
        const handle = try self.allocator.create(Handle);
        errdefer self.allocator.destroy(handle);
        handle.* = .{ .owner = self, .proxy = proxy, .shown = .{ .id = self.next_id }, .pending = .{ .id = self.next_id } };
        try self.announced.append(self.allocator, handle);
        self.next_id +%= 1;
        // The handle lives on even if the listener fails: `close` destroys it.
        if (c.zwlr_foreign_toplevel_handle_v1_add_listener(proxy, &handle_listener, handle) != 0) return error.ListenerFailed;
    }

    fn destroyHandle(self: *ForeignToplevels, handle: *Handle) void {
        c.zwlr_foreign_toplevel_handle_v1_destroy(handle.proxy);
        self.allocator.free(handle.shown.title);
        self.allocator.free(handle.shown.app_id);
        self.allocator.free(handle.pending.title);
        self.allocator.free(handle.pending.app_id);
        self.allocator.destroy(handle);
    }

    // Copies `text` into `slot`, freeing what was there. Out of memory keeps the old text.
    fn replaceText(self: *ForeignToplevels, slot: *[]const u8, text: []const u8) void {
        const copy = self.allocator.dupe(u8, text) catch return;
        self.allocator.free(slot.*);
        slot.* = copy;
    }

    // Moves the pending description onto the shown one (the compositor's `done`).
    fn commit(self: *ForeignToplevels, handle: *Handle) void {
        self.replaceText(&handle.shown.title, handle.pending.title);
        self.replaceText(&handle.shown.app_id, handle.pending.app_id);
        const was_activated = handle.shown.activated;
        handle.shown.activated = handle.pending.activated;
        handle.shown.minimized = handle.pending.minimized;
        handle.shown.maximized = handle.pending.maximized;
        if (handle.shown.activated and !was_activated) {
            self.activation_counter += 1;
            handle.shown.last_active = self.activation_counter;
        }
        self.changed = true;
        self.makeReady(handle);
    }

    fn makeReady(self: *ForeignToplevels, handle: *Handle) void {
        const index = indexOfHandle(self.announced.items, handle) orelse return;
        _ = self.announced.swapRemove(index);
        // Out of memory: the window is dropped rather than shown half-known.
        self.ready.append(self.allocator, handle) catch self.destroyHandle(handle);
    }

    fn remove(self: *ForeignToplevels, handle: *Handle) void {
        if (indexOfHandle(self.ready.items, handle)) |index| {
            _ = self.ready.orderedRemove(index);
            self.changed = true;
        } else if (indexOfHandle(self.announced.items, handle)) |index| {
            _ = self.announced.swapRemove(index);
        }
        self.destroyHandle(handle);
    }

    // libwayland keeps pointers to these, so they must outlive every binding.
    const manager_listener: c.struct_zwlr_foreign_toplevel_manager_v1_listener = .{
        .toplevel = handleToplevel,
        .finished = handleFinished,
    };
    const handle_listener: c.struct_zwlr_foreign_toplevel_handle_v1_listener = .{
        .title = handleTitle,
        .app_id = handleAppId,
        .output_enter = handleOutputEvent,
        .output_leave = handleOutputEvent,
        .state = handleState,
        .done = handleDone,
        .closed = handleClosed,
        .parent = handleParent,
    };

    fn handleToplevel(data: ?*anyopaque, _: ?*Manager, proxy: ?*HandleProxy) callconv(.c) void {
        const self: *ForeignToplevels = @ptrCast(@alignCast(data.?));
        const handle_proxy = proxy orelse return;
        self.addAnnounced(handle_proxy) catch {
            // Without memory the window cannot be followed; the compositor
            // still holds it, we just never show it.
            std.log.warn("dock: cannot follow a window", .{});
        };
    }

    fn handleFinished(data: ?*anyopaque, _: ?*Manager) callconv(.c) void {
        const self: *ForeignToplevels = @ptrCast(@alignCast(data.?));
        self.finished = true;
    }

    fn handleTitle(data: ?*anyopaque, _: ?*HandleProxy, title: [*c]const u8) callconv(.c) void {
        const handle: *Handle = @ptrCast(@alignCast(data.?));
        handle.owner.replaceText(&handle.pending.title, std.mem.span(title));
    }

    fn handleAppId(data: ?*anyopaque, _: ?*HandleProxy, app_id: [*c]const u8) callconv(.c) void {
        const handle: *Handle = @ptrCast(@alignCast(data.?));
        handle.owner.replaceText(&handle.pending.app_id, std.mem.span(app_id));
    }

    // The dock shows every window on every output, so outputs are not tracked.
    fn handleOutputEvent(_: ?*anyopaque, _: ?*HandleProxy, _: ?*c.struct_wl_output) callconv(.c) void {}

    fn handleParent(_: ?*anyopaque, _: ?*HandleProxy, _: ?*HandleProxy) callconv(.c) void {}

    fn handleState(data: ?*anyopaque, _: ?*HandleProxy, states: [*c]c.struct_wl_array) callconv(.c) void {
        const handle: *Handle = @ptrCast(@alignCast(data.?));
        handle.pending.maximized = false;
        handle.pending.minimized = false;
        handle.pending.activated = false;
        const bytes: [*]const u8 = @ptrCast(states.*.data orelse return);
        const values = std.mem.bytesAsSlice(u32, bytes[0..states.*.size]);
        for (values) |value| applyState(&handle.pending, value);
    }

    fn handleDone(data: ?*anyopaque, _: ?*HandleProxy) callconv(.c) void {
        const handle: *Handle = @ptrCast(@alignCast(data.?));
        handle.owner.commit(handle);
    }

    fn handleClosed(data: ?*anyopaque, _: ?*HandleProxy) callconv(.c) void {
        const handle: *Handle = @ptrCast(@alignCast(data.?));
        handle.owner.remove(handle);
    }
};

fn indexOfHandle(list: []const *ForeignToplevels.Handle, handle: *ForeignToplevels.Handle) ?usize {
    return std.mem.indexOfScalar(*ForeignToplevels.Handle, list, handle);
}

// Sets the flag a protocol state value names; other states are not needed.
fn applyState(target: *Toplevel, value: u32) void {
    switch (value) {
        c.ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_MAXIMIZED => target.maximized = true,
        c.ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_MINIMIZED => target.minimized = true,
        c.ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_ACTIVATED => target.activated = true,
        else => {},
    }
}

test "state values set their flags and ignore the others" {
    var toplevel = Toplevel{ .id = 1 };
    applyState(&toplevel, c.ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_ACTIVATED);
    applyState(&toplevel, c.ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_FULLSCREEN);
    try std.testing.expect(toplevel.activated);
    try std.testing.expect(!toplevel.minimized and !toplevel.maximized);
    applyState(&toplevel, c.ZWLR_FOREIGN_TOPLEVEL_HANDLE_V1_STATE_MINIMIZED);
    try std.testing.expect(toplevel.minimized);
}
