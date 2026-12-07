// SPDX-License-Identifier: GPL-3.0-or-later
//! Carries out the requests sources leave for each other: the receiver the
//! request router hands each request to (see request_router.zig). This is
//! the one file that knows which source does what another one asked for,
//! so sources never call each other.
//!
//! Delivering only changes the sources' state. What the bars must be shown
//! afterwards, and a lock (which needs the bars to take the screen), wait
//! until `finish`, so routing can be tested without any bars, and a source
//! changed by several requests is shown once.

const std = @import("std");
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const Sources = @import("sources.zig").Sources;
const Request = @import("request.zig").Request;
const request_router = @import("request_router.zig");
const RequestRouter = request_router.RequestRouter;
const power_actions = @import("../power/power_actions.zig");
const panel_data = @import("../controls/panel_data.zig");
const Demand = @import("../controls/reader_demand.zig").Demand;
const ControlAction = @import("../controls/control_action.zig").Action;

/// One member of `Sources`.
pub const SourceName = std.meta.FieldEnum(Sources);

/// The sources whose state a delivery changed.
pub const ShowSet = std.EnumSet(SourceName);

/// Hands requests to the sources that carry them out, for one drain.
pub const RequestDelivery = struct {
    sources: *Sources,
    /// The current config, which the data readers follow too.
    config: *const schema.Config,
    /// The sources to show the bars once the drain ends.
    to_show: ShowSet = .empty,
    /// The lock asked for, done once the drain ends; the last one wins.
    lock_wanted: ?power_actions.LockRequest = null,

    /// Carries out one request (the router's receiver contract). Nothing
    /// here asks for more, so `router` is not used yet.
    pub fn deliver(self: *RequestDelivery, request: Request, router: *RequestRouter) void {
        _ = router;
        const sources = self.sources;
        switch (request) {
            .volume_changed => {
                if (sources.osd.observeVolume(sources.audio.reading)) self.to_show.insert(.osd);
            },
            .windows_changed => {
                if (sources.overview.refresh(sources.mango.watchedState())) self.to_show.insert(.overview);
            },
            .lock => |lock_request| self.lock_wanted = lock_request,
            .show_power_menu => {
                _ = sources.power.command(.show);
                self.to_show.insert(.power);
            },
            .open_settings => {
                sources.settings.open();
                self.to_show.insert(.settings);
            },
            .control => |action| self.carryOutControl(action),
            .controls_demand => |demand| self.shareDemand(demand),
            .refresh_controls => {
                if (sources.controls.setData(self.controlsData())) self.to_show.insert(.controls);
            },
            .copy_text => |text| sources.clipboard.copyText(text),
            .screenshot_saved => self.shareScreenshot(),
        }
    }

    /// Does the waiting lock, then shows the bars every source that changed.
    pub fn finish(self: *RequestDelivery, bars: *BarSet) void {
        if (self.lock_wanted) |lock_request| self.lock(lock_request, bars);
        self.lock_wanted = null;
        inline for (@typeInfo(Sources).@"struct".field_names) |name| {
            if (self.to_show.contains(@field(SourceName, name))) @field(self.sources, name).show(bars);
        }
        self.to_show = .empty;
    }

    // With `lock_then_suspend` the suspend waits for the lock, or runs at
    // once when the lock cannot start.
    fn lock(self: *RequestDelivery, lock_request: power_actions.LockRequest, bars: *BarSet) void {
        const sources = self.sources;
        if (lock_request == .lock_then_suspend) sources.lock.suspendWhenLocked();
        _ = sources.lockScreen(bars);
        if (sources.lock.isActive()) return;
        if (lock_request == .lock_then_suspend) power_actions.suspendSession();
        sources.lock.suspend_once_locked = false;
    }

    // Opens or closes the readers the open control centre needs.
    fn shareDemand(self: *RequestDelivery, demand: Demand) void {
        const sources = self.sources;
        sources.system.wantForControls(demand, self.config);
        sources.audio.wantForControls(demand.audio, self.config);
        sources.music.wantForControls(demand.music, self.config);
        sources.osd.wantForControls(demand.brightness, self.config);
        self.to_show.insert(.system);
        self.to_show.insert(.audio);
        self.to_show.insert(.music);
        self.to_show.insert(.osd);
    }

    // What the readers know that the control centre's sections show.
    fn controlsData(self: *RequestDelivery) panel_data.Data {
        const sources = self.sources;
        var data = panel_data.Data{};
        sources.system.fillControlsData(&data);
        sources.notifications.fillControlsData(&data.notifications);
        data.audio = sources.audio.reading;
        data.brightness = sources.osd.brightness_percent;
        data.music = sources.music.currentReading();
        const wants_idle = sources.controls.centre.settings.toggles.contains(.idle_inhibit);
        data.idle_inhibit_available = wants_idle and sources.controls.idleInhibitAvailable();
        data.idle_inhibit_on = sources.controls.idleInhibited();
        return data;
    }

    // Hands what one control asked for to the source that owns the thing.
    fn carryOutControl(self: *RequestDelivery, action: ControlAction) void {
        const sources = self.sources;
        switch (action) {
            .set_wifi => |on| {
                logToggle("wifi", on);
                sources.system.setWifiEnabled(on);
            },
            .set_bluetooth => |on| {
                logToggle("bluetooth", on);
                sources.system.setBluetoothPower(on);
            },
            .set_dnd => |on| {
                logToggle("dnd", on);
                sources.notifications.setDnd(on);
            },
            .set_idle_inhibit => |on| {
                logToggle("idle_inhibit", on);
                sources.controls.setIdleInhibit(on);
            },
            .set_volume => |percent| {
                std.log.info("controls: set volume {d}", .{percent});
                sources.audio.setVolume(percent);
            },
            .toggle_mute => sources.audio.toggleMute(),
            .set_brightness => |percent| sources.controls.setBrightness(&self.config.osd, percent),
            .join_access_point => |index| sources.system.activateAccessPoint(index),
            .toggle_bluetooth_device => |index| sources.system.toggleBluetoothDevice(index),
            .music => |control| sources.music.send(control),
            .pick_notification => |id| sources.notifications.pickFromHistory(id),
            .clear_notifications => sources.notifications.clearHistory(),
        }
    }

    // Copies the saved picture (through the clipboard history when it takes
    // it) and announces it, as the screenshot settings ask, then frees it.
    fn shareScreenshot(self: *RequestDelivery) void {
        const sources = self.sources;
        const screenshot = &sources.screenshot;
        const saved = screenshot.savedPicture() orelse return;
        defer screenshot.forgetSaved();
        if (screenshot.settings.copy) {
            screenshot.finishCopy(saved.png, sources.clipboard.copyImage(saved.png));
        }
        if (screenshot.settings.notify) {
            const announcement = screenshot.announcement(saved);
            _ = sources.notifications.postInternal(announcement.notification, announcement.folder);
        }
    }
};

fn logToggle(name: []const u8, on: bool) void {
    std.log.info("controls: toggle {s} {s}", .{ name, if (on) "on" else "off" });
}

// Tests drive the real sources, closed or opened by a config that shows
// nothing, so no request reaches the outside world and no bars are needed.
const testing = std.testing;
const RequestTag = std.meta.Tag(Request);
const screenshot_tool = @import("../screenshot/screenshot_tool.zig");

fn quietConfig() schema.Config {
    var config = schema.Config{};
    config.bar.left = .{};
    config.bar.center = .{};
    config.bar.right = .{};
    return config;
}

fn expectPending(router: *const RequestRouter, expected: []const RequestTag) !void {
    var tags: [request_router.capacity]RequestTag = undefined;
    const pending = router.queue.pending();
    for (pending, 0..) |request, index| tags[index] = request;
    try testing.expectEqualSlices(RequestTag, expected, tags[0..pending.len]);
}

test "the power menu's lock then suspend becomes one lock for the end of the drain" {
    var sources = Sources.init(testing.io, testing.allocator, .{});
    defer sources.close();
    const config = quietConfig();
    var router = RequestRouter{};
    sources.power.lock_request = .lock_then_suspend;

    sources.leaveRequests(&router);
    try expectPending(&router, &.{.lock});
    var delivery = RequestDelivery{ .sources = &sources, .config = &config };
    router.drain(&delivery);

    try testing.expectEqual(@as(?power_actions.LockRequest, .lock_then_suspend), delivery.lock_wanted);
    try testing.expectEqual(@as(usize, 0), delivery.to_show.count());
    // Asked once: the next turn leaves nothing.
    sources.leaveRequests(&router);
    try expectPending(&router, &.{});
}

test "a volume change goes to the OSD and a Mango change to the overview" {
    var sources = Sources.init(testing.io, testing.allocator, .{});
    defer sources.close();
    const config = quietConfig();
    var router = RequestRouter{};
    sources.audio.level_changed = true;
    sources.mango.state_changed = true;

    sources.leaveRequests(&router);
    try expectPending(&router, &.{ .windows_changed, .volume_changed });
    var delivery = RequestDelivery{ .sources = &sources, .config = &config };
    router.drain(&delivery);

    // Both are closed, so neither has anything new to show.
    try testing.expect(!delivery.to_show.contains(.osd));
    try testing.expect(!delivery.to_show.contains(.overview));
    try testing.expect(!sources.audio.level_changed);
    try testing.expect(!sources.mango.state_changed);
}

test "the control centre's requests reach the power menu, settings and readers" {
    var sources = Sources.init(testing.io, testing.allocator, .{});
    defer sources.close();
    const config = quietConfig();
    sources.sync(&config);
    var router = RequestRouter{};
    sources.controls.power_menu_wanted = true;
    sources.controls.settings_window_wanted = true;
    sources.controls.pending[0] = .toggle_mute;
    sources.controls.pending_len = 1;
    // The panel wants other readers than the ones handed over last.
    sources.controls.shared_demand = .{ .audio = true };

    sources.leaveRequests(&router);
    try expectPending(&router, &.{ .show_power_menu, .open_settings, .control, .controls_demand });
    var delivery = RequestDelivery{ .sources = &sources, .config = &config };
    router.drain(&delivery);

    inline for (.{ .power, .settings, .system, .audio, .music, .osd }) |name| {
        try testing.expect(delivery.to_show.contains(name));
    }
    try testing.expect(!delivery.to_show.contains(.controls));
}

test "the launcher's calculator answer is left for the clipboard" {
    var sources = Sources.init(testing.io, testing.allocator, .{});
    defer sources.close();
    const config = quietConfig();
    var router = RequestRouter{};
    @memcpy(sources.launcher.launcher.copy_bytes[0..2], "14");
    sources.launcher.launcher.copy_len = 2;

    sources.leaveRequests(&router);
    try expectPending(&router, &.{.copy_text});
    try testing.expectEqualStrings("14", router.queue.pending()[0].copy_text);
    var delivery = RequestDelivery{ .sources = &sources, .config = &config };
    // The clipboard is off, so the copy is dropped quietly.
    router.drain(&delivery);
    try testing.expectEqual(@as(usize, 0), router.queue.len);
}

test "a saved screenshot is copied and announced, then freed" {
    var sources = Sources.init(testing.io, testing.allocator, .{});
    defer sources.close();
    const config = quietConfig();
    var router = RequestRouter{};
    sources.screenshot.settings.copy = true;
    sources.screenshot.settings.notify = true;
    const png = try testing.allocator.dupe(u8, "picture");
    sources.screenshot.pending = screenshot_tool.Saved{ .png = png, .width = 1, .height = 1 };

    sources.leaveRequests(&router);
    try expectPending(&router, &.{.screenshot_saved});
    var delivery = RequestDelivery{ .sources = &sources, .config = &config };
    // The clipboard and notifications are off: both are tried, neither
    // takes it, and the picture is still freed (the test allocator checks).
    router.drain(&delivery);

    try testing.expect(sources.screenshot.savedPicture() == null);
    sources.leaveRequests(&router);
    try expectPending(&router, &.{});
}
