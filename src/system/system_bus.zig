// SPDX-License-Identifier: GPL-3.0-or-later
//! The one system bus connection the battery, network and bluetooth
//! indicators share. It is opened only while a bar shows one of them or an
//! open control centre needs one of their readers, so the default config
//! never touches the system bus.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const Bus = @import("../dbus/bus.zig").Bus;
const Demand = @import("../controls/reader_demand.zig").Demand;

const log = std.log.scoped(.system_bus);

/// The bar modules that read system services over the system bus.
const modules = [_]schema.BarModule{ .battery, .network, .bluetooth };

/// True when a bar in `config` shows a module that needs the system bus,
/// or the control centre's `demand` asks for one of their readers.
pub fn isWanted(config: *const schema.Config, demand: Demand) bool {
    if (demand.needsSystemBus()) return true;
    for (modules) |module| {
        if (config.bar.shows(module)) return true;
    }
    return false;
}

/// A system bus connection that may be closed. Copies are not allowed: the
/// readers get the `Bus` from `connection()` and must stop before `close`.
pub const SystemBus = struct {
    bus: ?Bus = null,

    /// Connects to the system bus unless already connected. Logs why when it
    /// cannot; the caller tries again on the next config reload.
    pub fn open(self: *SystemBus) !void {
        if (self.bus != null) return;
        self.bus = Bus.openSystem() catch |err| {
            log.warn("system bus: unavailable ({s}), the indicators stay empty", .{@errorName(err)});
            return err;
        };
        log.info("system bus: open", .{});
    }

    /// Disconnects, if connected.
    pub fn close(self: *SystemBus) void {
        const bus = self.bus orelse return;
        bus.close();
        self.bus = null;
        log.info("system bus: closed", .{});
    }

    /// The connection, or null while closed.
    pub fn connection(self: *const SystemBus) ?Bus {
        return self.bus;
    }

    /// What to `poll` for on the bus right now, or null while closed.
    pub fn pollFd(self: *const SystemBus) !?posix.pollfd {
        const bus = self.bus orelse return null;
        return .{ .fd = try bus.fd(), .events = try bus.events(), .revents = 0 };
    }

    /// How long `poll` may wait before the bus needs `process`; -1 when it
    /// has nothing pending.
    pub fn timeoutMs(self: *const SystemBus) !i32 {
        const bus = self.bus orelse return -1;
        return try bus.timeoutMs() orelse -1;
    }

    /// Handles what arrived on the bus; the readers' matches run from here.
    /// An error means the bus is gone.
    pub fn process(self: *SystemBus) !void {
        const bus = self.bus orelse return;
        try bus.process();
    }
};

test "the default config does not want the system bus" {
    const config = schema.Config{};
    try std.testing.expect(!isWanted(&config, .{}));
}

test "an open control centre that lists connections wants the system bus" {
    const config = schema.Config{};
    try std.testing.expect(isWanted(&config, .{ .bluetooth = true }));
    try std.testing.expect(!isWanted(&config, .{ .audio = true, .music = true }));
}

test "a bar with an indicator wants the system bus" {
    var config = schema.Config{};
    config.bar.right = schema.ModuleList.of(&.{ .battery, .clock });
    try std.testing.expect(isWanted(&config, .{}));
    config.bar.right = schema.ModuleList.of(&.{.bluetooth});
    try std.testing.expect(isWanted(&config, .{}));
    config.bar.enabled = false;
    try std.testing.expect(!isWanted(&config, .{}));
}

test "a closed bus has nothing to poll" {
    var system_bus = SystemBus{};
    try std.testing.expect(try system_bus.pollFd() == null);
    try std.testing.expectEqual(@as(i32, -1), try system_bus.timeoutMs());
    try system_bus.process();
    system_bus.close();
}
