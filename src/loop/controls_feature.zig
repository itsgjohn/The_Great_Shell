// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the control centre into the loop: it follows `[controls]`, runs
//! the `controls toggle|show|hide` commands, takes the keys and clicks the
//! panel delivers, keeps the header's uptime current (the loop's poll
//! timeout, only while the panel is open and shows the header), runs the
//! settings command, keeps the idle inhibit toggle's inhibitor, and leaves
//! requests when the panel wants the power menu, the settings window,
//! different data readers or fresh data. It polls nothing.

const std = @import("std");
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const poll_slot = @import("poll_slot.zig");
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const Connection = @import("../wayland/connection.zig").Connection;
const IdleInhibitor = @import("../wayland/idle_inhibitor.zig").IdleInhibitor;
const control_centre = @import("../controls/control_centre.zig");
const system_info = @import("../controls/system_info.zig");
const Demand = @import("../controls/reader_demand.zig").Demand;
const panel_data = @import("../controls/panel_data.zig");
const brightness_control = @import("../brightness/brightness_control.zig");
const exec_line = @import("../launcher/exec_line.zig");
const spawner = @import("../launcher/spawner.zig");
const nowMs = @import("../anim/monotonic.zig").nowMs;
const RequestRouter = @import("request_router.zig").RequestRouter;

/// Most requests from controls held until the loop carries them out; one
/// turn of the loop hands over a handful of clicks at most.
const pending_capacity = 8;

/// The control centre as a loop feature (see `sources.zig`).
pub const ControlsFeature = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    /// Where the settings command runs; null means the shell's own folder.
    home: ?[]const u8,
    centre: control_centre.ControlCentre = .{},
    /// The readers last handed to the other sources.
    shared_demand: Demand = .{},
    /// Set when the panel asked for the power menu, until `leaveRequests` asks for it.
    power_menu_wanted: bool = false,
    /// True while the shell's own settings window is on: the settings
    /// button opens it instead of running `settings_command`.
    settings_window_on: bool = false,
    /// Set when the panel asked for the settings window, until `leaveRequests` asks for it.
    settings_window_wanted: bool = false,
    /// Requests from controls, oldest first, until `leaveRequests` passes them on.
    pending: [pending_capacity]control_centre.Action = undefined,
    pending_len: usize = 0,
    /// When the shown uptime next changes (monotonic ms); null while it is
    /// not shown.
    uptime_due_ms: ?i64 = null,
    /// The compositor connection the idle inhibitor uses; null until `attach`.
    connection: ?*const Connection = null,
    /// The idle inhibit toggle's inhibitor: a 1x1 surface while on. It is
    /// not an overlay, as nobody sees or clicks it.
    idle_inhibitor: IdleInhibitor = .{},

    /// A closed source; `attach` and `sync` set it up.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, home: ?[]const u8) ControlsFeature {
        return .{ .io = io, .allocator = allocator, .home = home };
    }

    /// Lets the idle inhibitor reach the compositor; `connection` must
    /// outlive the source.
    pub fn attach(self: *ControlsFeature, connection: *const Connection) void {
        self.connection = connection;
    }

    /// Follows the `[controls]` (and `[power]`) settings.
    pub fn sync(self: *ControlsFeature, config: *const schema.Config) void {
        self.centre.sync(config);
        self.settings_window_on = config.settings.enabled;
        self.followUptime();
    }

    /// Hides the panel and lets the screen idle again.
    pub fn close(self: *ControlsFeature) void {
        self.centre.sync(&schema.Config{});
        self.uptime_due_ms = null;
        self.idle_inhibitor.deinit();
    }

    /// True when the compositor can inhibit idle; logs once when it cannot.
    pub fn idleInhibitAvailable(self: *ControlsFeature) bool {
        const connection = self.connection orelse return false;
        return self.idle_inhibitor.isAvailable(connection);
    }

    /// True while idling is inhibited.
    pub fn idleInhibited(self: *const ControlsFeature) bool {
        return self.idle_inhibitor.isOn();
    }

    /// Turns the idle inhibit on or off; a failure is logged and leaves it off.
    pub fn setIdleInhibit(self: *ControlsFeature, on: bool) void {
        const connection = self.connection orelse return;
        self.idle_inhibitor.set(self.allocator, connection, on);
    }

    /// Draws the inhibitor's surface when the compositor asked, and lets go
    /// when the compositor closed it. Call once per loop turn.
    pub fn drawIdleInhibitor(self: *ControlsFeature) !void {
        try self.idle_inhibitor.update();
    }

    /// The poll timeout until the uptime changes, or `wait_forever` while it
    /// is not shown. The controls own no file descriptors to poll.
    pub fn uptimeTimeout(self: *const ControlsFeature) i32 {
        const due = self.uptime_due_ms orelse return poll_slot.wait_forever;
        return @intCast(std.math.clamp(due - nowMs(), 0, std.math.maxInt(i32)));
    }

    /// Refreshes the uptime when its minute has turned; true when the panel
    /// must be shown again.
    pub fn refreshUptimeWhenDue(self: *ControlsFeature) bool {
        const due = self.uptime_due_ms orelse return false;
        if (nowMs() < due) return false;
        return self.refreshUptime();
    }

    /// Hands the panel what the centre shows (nothing while closed).
    pub fn show(self: *const ControlsFeature, bars: *BarSet) void {
        bars.showOverlay(.controls, self.centre.view());
    }

    /// The compositor closed a surface of the panel: mark it closed and
    /// hand the panel the empty view.
    pub fn surfaceGone(self: *ControlsFeature, bars: *BarSet) void {
        self.centre.surfaceGone();
        self.followUptime();
        self.show(bars);
    }

    /// Runs `verb`, as the bar's controls button does with `toggle`.
    pub fn command(self: *ControlsFeature, verb: control_centre.Verb) control_centre.CommandResult {
        const facts: control_centre.HeaderFacts = if (self.centre.wouldOpen(verb)) .{
            .user = system_info.userName(),
            .uptime_seconds = system_info.readUptimeSeconds(self.io),
        } else .{};
        const result = self.centre.command(verb, facts);
        self.followUptime();
        return result;
    }

    /// Handles one pressed or repeated key; `panel_height` is the panel's height
    /// when known. True when the panel must be shown again.
    pub fn handleKey(self: *ControlsFeature, key: KeyEvent.Key, panel_height: ?u32) bool {
        if (key.state == .repeated and !control_centre.isMovementKey(key.symbol)) return false;
        return self.finish(self.centre.handleKey(key.symbol, panel_height));
    }

    /// Handles what the pointer did on the panel or its backdrop. True when
    /// the panel must be shown again.
    pub fn handlePointer(self: *ControlsFeature, input: control_centre.PointerInput) bool {
        return self.finish(self.centre.handlePointer(input));
    }

    /// Asks the others for what the panel wants since the last call: the
    /// power menu, the settings window, what its controls asked for, other
    /// data readers, and (while open) what the readers know now.
    pub fn leaveRequests(self: *ControlsFeature, router: *RequestRouter) void {
        if (self.takePowerMenuRequest()) _ = router.push(.show_power_menu);
        if (self.takeSettingsRequest()) _ = router.push(.open_settings);
        while (self.nextAction()) |action| _ = router.push(.{ .control = action });
        if (self.takeDemandChange()) |demand| _ = router.push(.{ .controls_demand = demand });
        if (self.isOpen()) _ = router.push(.refresh_controls);
    }

    // The readers the panel wants now, when that changed since the last call.
    fn takeDemandChange(self: *ControlsFeature) ?Demand {
        const demand = self.centre.demand();
        if (std.meta.eql(demand, self.shared_demand)) return null;
        self.shared_demand = demand;
        return demand;
    }

    /// True while the panel is open.
    pub fn isOpen(self: *const ControlsFeature) bool {
        return self.centre.is_open;
    }

    /// Takes what the readers know now; true when the panel must be shown
    /// again.
    pub fn setData(self: *ControlsFeature, data: panel_data.Data) bool {
        return self.centre.setData(data);
    }

    // The oldest request from a control not yet carried out, or null.
    fn nextAction(self: *ControlsFeature) ?control_centre.Action {
        if (self.pending_len == 0) return null;
        const first = self.pending[0];
        self.pending_len -= 1;
        std.mem.copyForwards(control_centre.Action, self.pending[0..self.pending_len], self.pending[1 .. self.pending_len + 1]);
        return first;
    }

    /// Sets the backlight to `percent` for the brightness slider and says so
    /// in the log. The backlight watcher reports the change back.
    pub fn setBrightness(self: *ControlsFeature, osd: *const schema.Osd, percent: u8) void {
        std.log.info("controls: set brightness {d}", .{percent});
        _ = brightness_control.apply(self.io, osd, .{ .set = percent }) catch |err| {
            std.log.warn("controls: cannot set the brightness: {s}", .{@errorName(err)});
        };
    }

    // True once after the panel asked for the power menu.
    fn takePowerMenuRequest(self: *ControlsFeature) bool {
        const wanted = self.power_menu_wanted;
        self.power_menu_wanted = false;
        return wanted;
    }

    // True once after the panel asked for the settings window.
    fn takeSettingsRequest(self: *ControlsFeature) bool {
        const wanted = self.settings_window_wanted;
        self.settings_window_wanted = false;
        return wanted;
    }

    fn finish(self: *ControlsFeature, outcome: control_centre.Outcome) bool {
        if (outcome.action) |action| self.queue(action);
        if (outcome.request) |request| switch (request) {
            .open_power_menu => self.power_menu_wanted = true,
            .run_settings => if (self.settings_window_on) {
                std.log.info("controls: settings", .{});
                self.settings_window_wanted = true;
            } else self.runSettings(),
        };
        self.followUptime();
        return outcome.changed;
    }

    // A full queue drops the newest request: a person cannot click faster
    // than the loop turns, so this is a guard, not a case.
    fn queue(self: *ControlsFeature, action: control_centre.Action) void {
        if (self.pending_len == pending_capacity) return;
        self.pending[self.pending_len] = action;
        self.pending_len += 1;
    }

    // Starts or stops the uptime refresh to match the panel.
    fn followUptime(self: *ControlsFeature) void {
        if (!self.centre.showsUptime()) {
            self.uptime_due_ms = null;
            return;
        }
        if (self.uptime_due_ms == null) _ = self.refreshUptime();
    }

    fn refreshUptime(self: *ControlsFeature) bool {
        const seconds = system_info.readUptimeSeconds(self.io);
        const changed = self.centre.setUptime(seconds);
        // Without an uptime there is nothing to refresh: check again in a minute.
        const wait_ms = if (seconds) |known| system_info.msUntilNextMinute(known) else system_info.seconds_per_minute * std.time.ms_per_s;
        self.uptime_due_ms = nowMs() + wait_ms;
        return changed;
    }

    // Splits the settings command by the desktop-file quoting rules and runs
    // it detached in the home folder.
    fn runSettings(self: *ControlsFeature) void {
        const command_line = self.centre.settings.settings_command.slice();
        if (command_line.len == 0) return;
        std.log.info("controls: settings", .{});
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        const arguments = exec_line.split(arena.allocator(), command_line) catch |err| {
            std.log.warn("controls: cannot read the settings command \"{s}\": {s}", .{ command_line, @errorName(err) });
            return;
        };
        spawner.spawnDetached(self.allocator, arguments, self.home) catch |err| {
            std.log.warn("controls: cannot run \"{s}\": {s}", .{ command_line, @errorName(err) });
        };
    }
};

const testing = std.testing;

test "the commands answer with their state" {
    var source = ControlsFeature.init(testing.io, testing.allocator, null);
    defer source.close();
    try testing.expectEqual(control_centre.CommandResult.disabled, source.command(.show));
    try testing.expectEqual(poll_slot.wait_forever, source.uptimeTimeout());
}

test "an open panel refreshes its uptime and shares its demand once" {
    var source = ControlsFeature.init(testing.io, testing.allocator, null);
    defer source.close();
    var config = schema.Config{};
    config.controls.enabled = true;
    config.controls.sections = schema.SectionList.of(&.{ .header, .levels });
    source.sync(&config);
    try testing.expect(source.takeDemandChange() == null);
    try testing.expectEqual(control_centre.CommandResult.done, source.command(.show));
    try testing.expect(source.uptimeTimeout() >= 0);
    try testing.expect(source.centre.header.uptime.len > 0);
    const demand = source.takeDemandChange().?;
    try testing.expect(demand.audio and !demand.needsSystemBus());
    try testing.expect(source.takeDemandChange() == null);
    try testing.expectEqual(control_centre.CommandResult.done, source.command(.hide));
    try testing.expectEqual(Demand{}, source.takeDemandChange().?);
    try testing.expectEqual(poll_slot.wait_forever, source.uptimeTimeout());
}

test "without a connection the idle inhibit stays off and unavailable" {
    var source = ControlsFeature.init(testing.io, testing.allocator, null);
    defer source.close();
    try testing.expect(!source.idleInhibitAvailable());
    source.setIdleInhibit(true);
    try testing.expect(!source.idleInhibited());
    try source.drawIdleInhibitor();
}

test "requests from controls come out oldest first" {
    var source = ControlsFeature.init(testing.io, testing.allocator, null);
    source.queue(.toggle_mute);
    source.queue(.{ .set_volume = 30 });
    try testing.expectEqual(@as(?control_centre.Action, .toggle_mute), source.nextAction());
    try testing.expectEqual(@as(?control_centre.Action, .{ .set_volume = 30 }), source.nextAction());
    try testing.expect(source.nextAction() == null);
}
