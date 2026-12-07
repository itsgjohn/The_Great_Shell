// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the system-bus indicators into the loop: one slot for the shared
//! system bus, open only while a bar shows battery, network or bluetooth (or
//! the open control centre needs their readers), and each reader started
//! only while its module is shown or the control centre asks for it.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const SystemBus = @import("../system/system_bus.zig").SystemBus;
const system_bus = @import("../system/system_bus.zig");
const UPowerReader = @import("../battery/upower_reader.zig").UPowerReader;
const battery_state = @import("../battery/battery_state.zig");
const NetworkManagerReader = @import("../network/network_manager_reader.zig").NetworkManagerReader;
const network_state = @import("../network/network_state.zig");
const WifiReader = @import("../network/wifi_reader.zig").WifiReader;
const wifi_state = @import("../network/wifi_state.zig");
const BluezReader = @import("../bluetooth/bluez_reader.zig").BluezReader;
const bluetooth_state = @import("../bluetooth/bluetooth_state.zig");
const poll_slot = @import("poll_slot.zig");
const Demand = @import("../controls/reader_demand.zig").Demand;
const panel_data = @import("../controls/panel_data.zig");

const log = std.log.scoped(.system_bus);

/// The system-bus indicators as a loop source (see `sources.zig`).
pub const SystemSource = struct {
    /// Poll slots this source needs: the system bus.
    pub const slot_count = 1;

    /// Owns the readers while they run.
    allocator: std.mem.Allocator,
    bus: SystemBus = .{},
    battery: ?*UPowerReader = null,
    network: ?*NetworkManagerReader = null,
    /// The wifi details for the network popout; only while popouts are on.
    wifi: ?*WifiReader = null,
    bluetooth: ?*BluezReader = null,
    /// Set by `setPollFds` when the bus has work due without a readable fd.
    work_due: bool = false,
    /// The readers the open control centre needs as well as the bar's.
    controls_demand: Demand = .{},

    /// A closed source; `sync` opens it when the config shows an indicator.
    pub fn init(allocator: std.mem.Allocator) SystemSource {
        return .{ .allocator = allocator };
    }

    /// Opens or closes the bus and starts or stops each reader to match
    /// `config`.
    pub fn sync(self: *SystemSource, config: *const schema.Config) void {
        if (!system_bus.isWanted(config, self.controls_demand)) return self.close();
        // `open` has logged why it failed; a reload tries again.
        self.bus.open() catch return;
        self.syncBattery(config);
        self.syncNetwork(config);
        self.syncWifi(config);
        self.syncBluetooth(config);
    }

    fn syncBattery(self: *SystemSource, config: *const schema.Config) void {
        const wanted = config.bar.shows(.battery);
        if (!wanted) return self.stopBattery();
        if (self.battery != null) return;
        const bus = self.bus.connection() orelse return;
        self.battery = UPowerReader.start(self.allocator, bus) catch |err| {
            log.warn("battery: cannot follow UPower: {s}", .{@errorName(err)});
            return;
        };
    }

    fn stopBattery(self: *SystemSource) void {
        const reader = self.battery orelse return;
        reader.stop();
        self.battery = null;
    }

    fn syncNetwork(self: *SystemSource, config: *const schema.Config) void {
        if (!config.bar.shows(.network) and !self.controls_demand.network) return self.stopNetwork();
        if (self.network != null) return;
        const bus = self.bus.connection() orelse return;
        self.network = NetworkManagerReader.start(self.allocator, bus) catch |err| {
            log.warn("network: cannot follow NetworkManager: {s}", .{@errorName(err)});
            return;
        };
    }

    fn stopNetwork(self: *SystemSource) void {
        const reader = self.network orelse return;
        reader.stop();
        self.network = null;
    }

    fn syncWifi(self: *SystemSource, config: *const schema.Config) void {
        const for_popout = config.bar.shows(.network) and config.bar.popouts;
        if (!for_popout and !self.controls_demand.wifi) return self.stopWifi();
        if (self.wifi != null) return;
        const bus = self.bus.connection() orelse return;
        self.wifi = WifiReader.start(self.allocator, bus) catch |err| {
            log.warn("network: cannot follow wifi: {s}", .{@errorName(err)});
            return;
        };
    }

    fn stopWifi(self: *SystemSource) void {
        const reader = self.wifi orelse return;
        reader.stop();
        self.wifi = null;
    }

    /// Takes what the control centre needs and opens or closes to match.
    pub fn wantForControls(self: *SystemSource, demand: Demand, config: *const schema.Config) void {
        self.controls_demand = demand;
        self.sync(config);
    }

    /// Copies what the readers know into the control centre's `data`; a
    /// reader that is not running leaves its part empty.
    pub fn fillControlsData(self: *const SystemSource, data: *panel_data.Data) void {
        data.network = if (self.network) |reader| reader.reading else .{};
        data.wifi = if (self.wifi) |reader| reader.details else .{};
        data.bluetooth = if (self.bluetooth) |reader| reader.reading else .{};
        data.bluetooth_details = if (self.bluetooth) |reader| reader.details else .{};
    }

    /// Switches the wifi radio (the network popout's toggle).
    pub fn setWifiEnabled(self: *SystemSource, on: bool) void {
        const reader = self.wifi orelse return;
        reader.setEnabled(on);
    }

    /// Joins listed access point `index` (the network popout's list).
    pub fn activateAccessPoint(self: *SystemSource, index: u8) void {
        const reader = self.wifi orelse return;
        reader.activate(index);
    }

    /// Switches the bluetooth adapter (the bluetooth popout's switch).
    pub fn setBluetoothPower(self: *SystemSource, on: bool) void {
        const reader = self.bluetooth orelse return;
        reader.setPowered(on);
    }

    /// Connects or disconnects listed device `index` (the bluetooth popout).
    pub fn toggleBluetoothDevice(self: *SystemSource, index: u8) void {
        const reader = self.bluetooth orelse return;
        reader.toggleDevice(index);
    }

    fn syncBluetooth(self: *SystemSource, config: *const schema.Config) void {
        if (!config.bar.shows(.bluetooth) and !self.controls_demand.bluetooth) return self.stopBluetooth();
        if (self.bluetooth != null) return;
        const bus = self.bus.connection() orelse return;
        self.bluetooth = BluezReader.start(self.allocator, bus) catch |err| {
            log.warn("bluetooth: cannot follow BlueZ: {s}", .{@errorName(err)});
            return;
        };
    }

    fn stopBluetooth(self: *SystemSource) void {
        const reader = self.bluetooth orelse return;
        reader.stop();
        self.bluetooth = null;
    }

    /// Stops every reader, then closes the bus.
    pub fn close(self: *SystemSource) void {
        // Readers first: their matches live on the bus.
        self.stopBattery();
        self.stopWifi();
        self.stopNetwork();
        self.stopBluetooth();
        self.bus.close();
    }

    /// Points the slot at the bus and returns how long `poll` may wait:
    /// forever unless the bus has work due.
    pub fn setPollFds(self: *SystemSource, slots: *[slot_count]posix.pollfd) i32 {
        slots[0].fd = poll_slot.unused_fd;
        self.work_due = false;
        // A failing bus is seen and handled by the next `process`.
        const slot = self.bus.pollFd() catch return self.dueNow();
        slots[0] = slot orelse return poll_slot.wait_forever;
        const timeout_ms = self.bus.timeoutMs() catch return self.dueNow();
        self.work_due = timeout_ms >= 0;
        return timeout_ms;
    }

    fn dueNow(self: *SystemSource) i32 {
        self.work_due = true;
        return 0;
    }

    /// Lets the bus run the readers; true when a bar should be shown the
    /// state again. A broken bus closes everything until the next reload.
    pub fn process(self: *SystemSource, slots: *const [slot_count]posix.pollfd) bool {
        if (self.bus.connection() == null) return false;
        if (slots[0].revents == 0 and !self.work_due) return false;
        self.bus.process() catch |err| {
            log.warn("system bus: stopped: {s}", .{@errorName(err)});
            self.close();
            return true;
        };
        return self.takeChanges();
    }

    // True when any reader has news.
    fn takeChanges(self: *SystemSource) bool {
        // All are asked, so no one's news is left for later.
        const battery_changed = if (self.battery) |reader| reader.takeChanged() else false;
        const network_changed = if (self.network) |reader| reader.takeChanged() else false;
        const wifi_changed = if (self.wifi) |reader| reader.takeChanged() else false;
        const bluetooth_changed = if (self.bluetooth) |reader| reader.takeChanged() else false;
        return battery_changed or network_changed or wifi_changed or bluetooth_changed;
    }

    /// Hands the bars every indicator's state; a stopped reader shows none.
    pub fn show(self: *const SystemSource, bars: *BarSet) void {
        const reading = if (self.battery) |reader| reader.reading else battery_state.Reading{};
        bars.update(.{ .battery = reading });
        const network = if (self.network) |reader| reader.reading else network_state.Reading{};
        bars.update(.{ .network = network });
        const wifi = if (self.wifi) |reader| reader.details else wifi_state.Details{};
        bars.showWifi(wifi);
        const bluetooth = if (self.bluetooth) |reader| reader.reading else bluetooth_state.Reading{};
        bars.update(.{ .bluetooth = bluetooth });
        const bluetooth_details = if (self.bluetooth) |reader| reader.details else bluetooth_state.Details{};
        bars.showBluetoothDetails(bluetooth_details);
    }
};

test "the default config opens no system bus" {
    var source = SystemSource.init(std.testing.allocator);
    defer source.close();
    var slots: [SystemSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    const config = schema.Config{};

    source.sync(&config);

    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    try std.testing.expectEqual(poll_slot.unused_fd, slots[0].fd);
    try std.testing.expect(!source.process(&slots));
    try std.testing.expect(source.bus.connection() == null);
}
