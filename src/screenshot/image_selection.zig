// SPDX-License-Identifier: GPL-3.0-or-later
//! Puts one screenshot on the clipboard as `image/png` when the clipboard
//! history is off: a data-control binding of its own, held only while the
//! picture is the seat's selection, and the pastes it serves. With the
//! history on, the clipboard source does this instead.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const Connection = @import("../wayland/connection.zig").Connection;
const DataControl = @import("../wayland/data_control.zig").DataControl;
const mime = @import("../clipboard/mime.zig");
const Sender = @import("../clipboard/sender.zig").Sender;

const log = std.log.scoped(.screenshot);

/// Pastes served at once; more are refused.
pub const max_senders = 2;

/// The picture on offer and the pastes being written.
pub const ImageSelection = struct {
    allocator: std.mem.Allocator,
    data_control: ?DataControl = null,
    /// The PNG on offer, owned here.
    png: ?[]u8 = null,
    senders: [max_senders]?Sender = @splat(null),

    /// Nothing on offer and nothing bound.
    pub fn init(allocator: std.mem.Allocator) ImageSelection {
        return .{ .allocator = allocator };
    }

    /// Lets go of the selection and the binding.
    pub fn close(self: *ImageSelection) void {
        for (&self.senders) |*slot| self.stopSender(slot);
        if (self.png) |bytes| self.allocator.free(bytes);
        self.png = null;
        if (self.data_control) |data_control| data_control.close();
        self.data_control = null;
    }

    /// Makes a copy of `png` the seat's selection, binding data-control
    /// first if needed.
    pub fn offer(self: *ImageSelection, connection: *const Connection, png: []const u8) !void {
        if (self.data_control == null) {
            self.data_control = try DataControl.open(self.allocator, connection);
        }
        const copy = try self.allocator.dupe(u8, png);
        errdefer self.allocator.free(copy);
        try self.data_control.?.setSelection(mime.offersFor(.image));
        if (self.png) |old| self.allocator.free(old);
        self.png = copy;
    }

    /// Takes the pastes asked for since the last turn. Once another client
    /// owns the selection and no paste is left, the binding goes.
    pub fn followCompositor(self: *ImageSelection) void {
        const data_control = self.data_control orelse return;
        // The binding also hears of other selections; they are not needed.
        _ = data_control.takeNewSelection();
        while (data_control.takeSendFd()) |fd| self.startSender(fd);
        if (data_control.isFinished() or !data_control.ownsSelection()) {
            if (self.hasSenders()) return;
            self.close();
        }
    }

    /// Points `slots` at the pastes being written.
    pub fn setPollFds(self: *const ImageSelection, slots: *[max_senders]posix.pollfd) void {
        for (self.senders, slots) |maybe_sender, *slot| {
            const sender = maybe_sender orelse continue;
            slot.* = .{ .fd = sender.fd, .events = posix.POLL.OUT, .revents = 0 };
        }
    }

    /// Writes to the pastes whose pipes have room.
    pub fn process(self: *ImageSelection, slots: *const [max_senders]posix.pollfd) void {
        for (&self.senders, slots) |*maybe_sender, slot| {
            if (slot.revents == 0) continue;
            const sender = if (maybe_sender.*) |*sender| sender else continue;
            if (sender.writeAvailable() == .done) self.stopSender(maybe_sender);
        }
    }

    fn hasSenders(self: *const ImageSelection) bool {
        for (self.senders) |sender| {
            if (sender != null) return true;
        }
        return false;
    }

    fn startSender(self: *ImageSelection, fd: linux.fd_t) void {
        const bytes = self.png orelse {
            _ = linux.close(fd);
            return;
        };
        for (&self.senders) |*slot| {
            if (slot.* != null) continue;
            var sender = Sender.start(self.allocator, fd, bytes) catch |err| {
                log.warn("screenshot: cannot serve a paste: {s}", .{@errorName(err)});
                return;
            };
            if (sender.writeAvailable() == .done) return sender.deinit(self.allocator);
            slot.* = sender;
            return;
        }
        log.warn("screenshot: too many pastes at once, one refused", .{});
        _ = linux.close(fd);
    }

    fn stopSender(self: *ImageSelection, slot: *?Sender) void {
        if (slot.*) |*sender| sender.deinit(self.allocator);
        slot.* = null;
    }
};

test "a closed selection binds nothing and polls nothing" {
    var selection = ImageSelection.init(std.testing.allocator);
    defer selection.close();
    selection.followCompositor();
    var slots: [max_senders]posix.pollfd = @splat(.{ .fd = -1, .events = 0, .revents = 0 });
    selection.setPollFds(&slots);
    for (slots) |slot| try std.testing.expectEqual(@as(linux.fd_t, -1), slot.fd);
}
