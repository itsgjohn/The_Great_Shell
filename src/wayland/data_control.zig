// SPDX-License-Identifier: GPL-3.0-or-later
//! The clipboard through the data-control protocol: it follows the seat's
//! selection without a focused surface, reads it through a pipe, and can set
//! a selection of its own. Binds `ext-data-control-v1` when the compositor
//! offers it, else the older `wlr-data-control-unstable-v1`. The two have the
//! same requests and events under different C names, so one generic binding
//! serves both. Bound only while the clipboard history is on.

const std = @import("std");
const linux = std.os.linux;
const c = @import("wayland_c");
const Connection = @import("connection.zig").Connection;
const globals = @import("globals.zig");
const mime_module = @import("../clipboard/mime.zig");
const Mime = mime_module.Mime;
const MimeSet = mime_module.MimeSet;

/// Most `send` requests queued before the clipboard takes them; more are
/// refused by closing their fd, which the asking client reads as empty.
const send_queue_capacity = 8;

/// The clipboard's view of the seat's selection, bound to whichever protocol
/// the compositor has.
pub const DataControl = union(enum) {
    ext: *Binding("ext_data_control"),
    wlr: *Binding("zwlr_data_control"),

    /// Binds a data-control manager and asks for the seat's data device.
    /// The current selection arrives as the first event. Free with `close`.
    pub fn open(allocator: std.mem.Allocator, connection: *const Connection) !DataControl {
        const seat_owner = connection.seatOwner() orelse return error.NoSeat;
        if (connection.ext_data_control) |global| {
            const version = globals.bindVersion(global.version, globals.ext_data_control_manager_version);
            return .{ .ext = try Binding("ext_data_control").create(allocator, connection, global.name, version, seat_owner.seat) };
        }
        if (connection.wlr_data_control) |global| {
            const version = globals.bindVersion(global.version, globals.wlr_data_control_manager_version);
            return .{ .wlr = try Binding("zwlr_data_control").create(allocator, connection, global.name, version, seat_owner.seat) };
        }
        return error.DataControlUnsupported;
    }

    /// Destroys every object and frees the binding.
    pub fn close(self: DataControl) void {
        switch (self) {
            inline else => |binding| binding.destroy(),
        }
    }

    /// The protocol in use, for the log.
    pub fn protocolName(self: DataControl) []const u8 {
        return switch (self) {
            .ext => "ext-data-control-v1",
            .wlr => "wlr-data-control-unstable-v1",
        };
    }

    /// The known types of a selection that arrived since the last call, or
    /// null when nothing new arrived (or the selection was cleared).
    pub fn takeNewSelection(self: DataControl) ?MimeSet {
        return switch (self) {
            inline else => |binding| binding.takeNewSelection(),
        };
    }

    /// Asks the selection's owner to write its data as `mime` into `fd`.
    /// libwayland sends a copy of `fd`, so the caller still closes its own.
    pub fn receive(self: DataControl, mime: Mime, fd: linux.fd_t) !void {
        return switch (self) {
            inline else => |binding| binding.receive(mime, fd),
        };
    }

    /// Makes the shell the selection's owner, offering `offers`. The data is
    /// asked for later through `takeSendFd`.
    pub fn setSelection(self: DataControl, offers: []const Mime) !void {
        return switch (self) {
            inline else => |binding| binding.setSelection(offers),
        };
    }

    /// The fd of the oldest unanswered request for the shell's selection, or
    /// null. The caller writes the data into it and closes it.
    pub fn takeSendFd(self: DataControl) ?linux.fd_t {
        return switch (self) {
            inline else => |binding| binding.takeSendFd(),
        };
    }

    /// True while the selection set by `setSelection` is still the seat's,
    /// that is until another client takes the selection.
    pub fn ownsSelection(self: DataControl) bool {
        return switch (self) {
            inline else => |binding| binding.source != null,
        };
    }

    /// True after the compositor ended the data device (its seat is gone).
    pub fn isFinished(self: DataControl) bool {
        return switch (self) {
            inline else => |binding| binding.finished,
        };
    }
};

/// One data-control binding. `prefix` is the C name before `_manager_v1`,
/// `_device_v1`, `_source_v1` and `_offer_v1`.
fn Binding(comptime prefix: []const u8) type {
    const Manager = @field(c, "struct_" ++ prefix ++ "_manager_v1");
    const Device = @field(c, "struct_" ++ prefix ++ "_device_v1");
    const Source = @field(c, "struct_" ++ prefix ++ "_source_v1");
    const Offer = @field(c, "struct_" ++ prefix ++ "_offer_v1");
    const DeviceListener = @field(c, "struct_" ++ prefix ++ "_device_v1_listener");
    const SourceListener = @field(c, "struct_" ++ prefix ++ "_source_v1_listener");
    const OfferListener = @field(c, "struct_" ++ prefix ++ "_offer_v1_listener");

    return struct {
        const Self = @This();

        /// An offer and the known types it announced.
        const OfferState = struct {
            proxy: *Offer,
            mimes: MimeSet = MimeSet.empty,
        };

        allocator: std.mem.Allocator,
        manager: *Manager,
        device: *Device,
        /// Offers announced but not yet named as a selection.
        announced: std.ArrayList(*OfferState) = .empty,
        /// The current selection's offer, if another client owns it.
        selection: ?*OfferState = null,
        has_new_selection: bool = false,
        /// The shell's own selection, while it owns it.
        source: ?*Source = null,
        send_fds: [send_queue_capacity]linux.fd_t = undefined,
        send_count: usize = 0,
        finished: bool = false,

        fn create(
            allocator: std.mem.Allocator,
            connection: *const Connection,
            name: u32,
            version: u32,
            seat: *c.struct_wl_seat,
        ) !*Self {
            const interface = &@field(c, prefix ++ "_manager_v1_interface");
            const proxy = c.wl_registry_bind(connection.registryProxy(), name, interface, version) orelse return error.OutOfMemory;
            const manager: *Manager = @ptrCast(proxy);
            errdefer call("_manager_v1_destroy", .{manager});
            const device = call("_manager_v1_get_data_device", .{ manager, seat }) orelse return error.OutOfMemory;
            errdefer call("_device_v1_destroy", .{device});
            const self = try allocator.create(Self);
            self.* = .{ .allocator = allocator, .manager = manager, .device = device };
            if (call("_device_v1_add_listener", .{ device, &device_listener, self }) != 0) {
                allocator.destroy(self);
                return error.DataDeviceListenerFailed;
            }
            return self;
        }

        fn destroy(self: *Self) void {
            for (self.announced.items) |offer| self.destroyOffer(offer);
            self.announced.deinit(self.allocator);
            if (self.selection) |offer| self.destroyOffer(offer);
            if (self.source) |source| call("_source_v1_destroy", .{source});
            for (self.send_fds[0..self.send_count]) |fd| _ = linux.close(fd);
            call("_device_v1_destroy", .{self.device});
            call("_manager_v1_destroy", .{self.manager});
            self.allocator.destroy(self);
        }

        fn takeNewSelection(self: *Self) ?MimeSet {
            if (!self.has_new_selection) return null;
            self.has_new_selection = false;
            const offer = self.selection orelse return null;
            return offer.mimes;
        }

        fn receive(self: *Self, mime: Mime, fd: linux.fd_t) !void {
            const offer = self.selection orelse return error.NoSelection;
            call("_offer_v1_receive", .{ offer.proxy, mime.name().ptr, fd });
        }

        fn setSelection(self: *Self, offers: []const Mime) !void {
            const source = call("_manager_v1_create_data_source", .{self.manager}) orelse return error.OutOfMemory;
            if (call("_source_v1_add_listener", .{ source, &source_listener, self }) != 0) {
                call("_source_v1_destroy", .{source});
                return error.DataSourceListenerFailed;
            }
            for (offers) |mime| call("_source_v1_offer", .{ source, mime.name().ptr });
            call("_device_v1_set_selection", .{ self.device, source });
            // Replaced: the old source gets no more requests, so it can go.
            if (self.source) |old| call("_source_v1_destroy", .{old});
            self.source = source;
        }

        fn takeSendFd(self: *Self) ?linux.fd_t {
            if (self.send_count == 0) return null;
            const fd = self.send_fds[0];
            std.mem.copyForwards(linux.fd_t, self.send_fds[0 .. self.send_count - 1], self.send_fds[1..self.send_count]);
            self.send_count -= 1;
            return fd;
        }

        fn destroyOffer(self: *Self, offer: *OfferState) void {
            call("_offer_v1_destroy", .{offer.proxy});
            self.allocator.destroy(offer);
        }

        // Removes the announced offer behind `proxy` from the list.
        fn claimAnnounced(self: *Self, proxy: *Offer) ?*OfferState {
            for (self.announced.items, 0..) |offer, index| {
                if (offer.proxy != proxy) continue;
                _ = self.announced.swapRemove(index);
                return offer;
            }
            return null;
        }

        fn addOffer(self: *Self, proxy: *Offer) void {
            const offer = self.allocator.create(OfferState) catch {
                // Without memory the offer cannot be followed; drop it.
                call("_offer_v1_destroy", .{proxy});
                return;
            };
            offer.* = .{ .proxy = proxy };
            if (call("_offer_v1_add_listener", .{ proxy, &offer_listener, offer }) != 0) {
                self.destroyOffer(offer);
                return;
            }
            self.announced.append(self.allocator, offer) catch self.destroyOffer(offer);
        }

        fn selectOffer(self: *Self, proxy: ?*Offer) void {
            if (self.selection) |old| self.destroyOffer(old);
            self.selection = null;
            self.has_new_selection = false;
            const new_proxy = proxy orelse return;
            self.selection = self.claimAnnounced(new_proxy) orelse return;
            self.has_new_selection = true;
        }

        fn queueSendFd(self: *Self, fd: linux.fd_t) void {
            if (self.send_count == send_queue_capacity) {
                _ = linux.close(fd);
                return;
            }
            self.send_fds[self.send_count] = fd;
            self.send_count += 1;
        }

        // Calls the C function `prefix ++ suffix`.
        fn call(comptime suffix: []const u8, arguments: anytype) ReturnOf(suffix) {
            return @call(.auto, @field(c, prefix ++ suffix), arguments);
        }

        fn ReturnOf(comptime suffix: []const u8) type {
            return @typeInfo(@TypeOf(@field(c, prefix ++ suffix))).@"fn".return_type.?;
        }

        // libwayland keeps pointers to these, so they must outlive every binding.
        const device_listener: DeviceListener = .{
            .data_offer = handleDataOffer,
            .selection = handleSelection,
            .finished = handleFinished,
            .primary_selection = handlePrimarySelection,
        };
        const source_listener: SourceListener = .{
            .send = handleSend,
            .cancelled = handleCancelled,
        };
        const offer_listener: OfferListener = .{ .offer = handleOfferMime };

        fn handleDataOffer(data: ?*anyopaque, _: ?*Device, proxy: ?*Offer) callconv(.c) void {
            const self: *Self = @ptrCast(@alignCast(data.?));
            self.addOffer(proxy orelse return);
        }

        fn handleSelection(data: ?*anyopaque, _: ?*Device, proxy: ?*Offer) callconv(.c) void {
            const self: *Self = @ptrCast(@alignCast(data.?));
            self.selectOffer(proxy);
        }

        // The middle-click selection is not part of the history.
        fn handlePrimarySelection(data: ?*anyopaque, _: ?*Device, proxy: ?*Offer) callconv(.c) void {
            const self: *Self = @ptrCast(@alignCast(data.?));
            const offer = self.claimAnnounced(proxy orelse return) orelse return;
            self.destroyOffer(offer);
        }

        fn handleFinished(data: ?*anyopaque, _: ?*Device) callconv(.c) void {
            const self: *Self = @ptrCast(@alignCast(data.?));
            self.finished = true;
        }

        fn handleOfferMime(data: ?*anyopaque, _: ?*Offer, name: [*c]const u8) callconv(.c) void {
            const offer: *OfferState = @ptrCast(@alignCast(data.?));
            const mime = Mime.fromName(std.mem.span(name)) orelse return;
            offer.mimes.insert(mime);
        }

        fn handleSend(data: ?*anyopaque, source: ?*Source, _: [*c]const u8, fd: i32) callconv(.c) void {
            const self: *Self = @ptrCast(@alignCast(data.?));
            if (source != self.source) {
                _ = linux.close(fd);
                return;
            }
            self.queueSendFd(fd);
        }

        // Another client took the selection.
        fn handleCancelled(data: ?*anyopaque, source: ?*Source) callconv(.c) void {
            const self: *Self = @ptrCast(@alignCast(data.?));
            const cancelled = source orelse return;
            call("_source_v1_destroy", .{cancelled});
            if (cancelled == self.source) self.source = null;
        }
    };
}

// Binding needs a compositor; the headless rig checks it. This makes sure
// both instances compile.
test {
    _ = Binding("ext_data_control");
    _ = Binding("zwlr_data_control");
    std.testing.refAllDecls(DataControl);
}
