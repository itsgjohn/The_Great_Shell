// SPDX-License-Identifier: GPL-3.0-or-later
//! The optional sources the loop follows (Mango, the clock, the tray, the
//! system-bus indicators, audio, music, the OSD, notifications, the polkit
//! agent, the keyring prompter, the popouts, the launcher, the power menu, the control centre,
//! the overview, the lock screen, the clipboard, the palette file, the
//! wallpaper, the screenshot tool, the settings window),
//! kept in one table so the loop handles them all the same way.
//!
//! Every source is a struct in its own file with:
//!   `pub const slot_count` - how many poll slots it needs,
//!   `sync(config)`         - open or close itself to match the config,
//!   `close()`              - close whatever is open,
//!   `setPollFds(slots)`    - fill its slots (unused fd when closed) and
//!                            return a `poll` timeout or `wait_forever`,
//!   `process(slots)`       - handle its ready slots; true when the bars
//!                            should be shown its state again,
//!   `show(bars)`           - hand its state to the bars.
//! Adding a source means writing that file and adding a field to `Sources`.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const poll_slot = @import("poll_slot.zig");
const MangoSource = @import("mango_source.zig").MangoSource;
const ClockSource = @import("clock_source.zig").ClockSource;
const TraySource = @import("tray_source.zig").TraySource;
const SystemSource = @import("system_source.zig").SystemSource;
const AudioSource = @import("audio_source.zig").AudioSource;
const MusicSource = @import("music_source.zig").MusicSource;
const PopoutSource = @import("popout_source.zig").PopoutSource;
const NotificationSource = @import("notification_source.zig").NotificationSource;
const keyring_source = @import("keyring_source.zig");
const polkit_source = @import("polkit_source.zig");
const PromptSource = @import("prompt_source.zig").PromptSource;
const OsdSource = @import("osd_source.zig").OsdSource;
const LauncherSource = @import("launcher_source.zig").LauncherSource;
const PowerSource = @import("power_source.zig").PowerSource;
const ControlsSource = @import("controls_source.zig").ControlsSource;
const LockSource = @import("lock_source.zig").LockSource;
const OverviewSource = @import("overview_source.zig").OverviewSource;
const ClipboardSource = @import("clipboard_source.zig").ClipboardSource;
const DockSource = @import("dock_source.zig").DockSource;
const SettingsSource = @import("settings_source.zig").SettingsSource;
const clipboard_module = @import("../clipboard/clipboard.zig");
const power_actions = @import("../power/power_actions.zig");
const launcher_module = @import("../launcher/launcher.zig");
const ThemeSource = @import("theme_source.zig").ThemeSource;
const WallpaperSource = @import("wallpaper_source.zig").WallpaperSource;
const screenshot_source = @import("screenshot_source.zig");
const wallpaper_state = @import("../wallpaper/wallpaper_state.zig");
const colors_path = @import("../theme_file/colors_path.zig");
const tray_service = @import("../tray/tray_service.zig");
const Demand = @import("../controls/reader_demand.zig").Demand;
const panel_data = @import("../controls/panel_data.zig");
const ControlAction = @import("../controls/control_action.zig").Action;

fn logToggle(name: []const u8, on: bool) void {
    std.log.info("controls: toggle {s} {s}", .{ name, if (on) "on" else "off" });
}

/// What the sources learnt from the shell's environment at start.
pub const Environment = struct {
    /// Mango's socket, null when Mango did not say.
    mango_path: ?[]const u8 = null,
    /// Where the tray looks for icon themes.
    tray: tray_service.Environment = .{},
    /// Where the generated palette file is looked for.
    theme: colors_path.Environment = .{},
    /// Where the launcher finds apps and keeps its use counts.
    launcher: launcher_module.Environment = .{},
    /// Where the power menu runs its commands and finds Mango.
    power: power_actions.Environment = .{},
    /// Where the clipboard keeps its starred entries.
    clipboard: clipboard_module.Environment = .{},
    /// Where the wallpaper remembers `wallpaper set`.
    wallpaper: wallpaper_state.Environment = .{},
    /// The keyring prompter's test answer (debug builds only).
    keyring: keyring_source.Environment = .{},
    /// The polkit agent's session, locale and test answer.
    polkit: polkit_source.Environment = .{},
    /// Where screenshots go and whether "Open folder" can work.
    screenshot: screenshot_source.Environment = .{},
};

// The screenshot tool also needs Mango's socket, for window mode.
fn screenshotEnvironment(environment: Environment) screenshot_source.Environment {
    var screenshot = environment.screenshot;
    screenshot.mango_path = environment.mango_path;
    return screenshot;
}

/// Every optional source, in the order the bars are shown their state.
pub const Sources = struct {
    mango: MangoSource,
    clock: ClockSource,
    tray: TraySource,
    system: SystemSource,
    audio: AudioSource,
    music: MusicSource,
    notifications: NotificationSource,
    keyring: keyring_source.KeyringSource,
    polkit: polkit_source.PolkitSource,
    /// The password card for the two above; keep it after them.
    prompt: PromptSource,
    popout: PopoutSource,
    osd: OsdSource,
    launcher: LauncherSource,
    power: PowerSource,
    controls: ControlsSource,
    overview: OverviewSource,
    lock: LockSource,
    clipboard: ClipboardSource,
    dock: DockSource,
    theme: ThemeSource,
    wallpaper: WallpaperSource,
    screenshot: screenshot_source.ScreenshotSource,
    settings: SettingsSource,

    const field_names = @typeInfo(Sources).@"struct".field_names;

    /// Poll slots all sources need together.
    pub const slot_count = countSlots();

    fn countSlots() usize {
        comptime var total: usize = 0;
        inline for (field_names) |name| total += @FieldType(Sources, name).slot_count;
        return total;
    }

    /// Where a source's slots start within the sources' slots.
    fn firstSlot(comptime name: []const u8) usize {
        comptime var first: usize = 0;
        inline for (field_names) |other| {
            if (std.mem.eql(u8, other, name)) return first;
            first += @FieldType(Sources, other).slot_count;
        }
        unreachable;
    }

    /// All sources closed; call `sync` to open the ones the config shows.
    /// `allocator` is kept for the sources' own use and frees what they keep.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: Environment) Sources {
        return .{
            .mango = MangoSource.init(io, allocator, environment.mango_path),
            .clock = .{},
            .tray = TraySource.init(io, allocator, environment.tray),
            .system = SystemSource.init(allocator),
            .audio = .{},
            .music = MusicSource.init(allocator),
            .notifications = NotificationSource.init(io, allocator, environment.tray),
            .keyring = keyring_source.KeyringSource.init(io, allocator, environment.keyring),
            .polkit = polkit_source.PolkitSource.init(allocator, environment.polkit),
            .prompt = .{},
            .popout = .{},
            .osd = OsdSource.init(io),
            .launcher = LauncherSource.init(io, allocator, environment.launcher),
            .power = PowerSource.init(io, allocator, environment.power),
            .controls = ControlsSource.init(io, allocator, environment.power.home),
            .overview = OverviewSource.init(io, allocator, environment.mango_path, environment.launcher.apps),
            .lock = .{},
            .clipboard = ClipboardSource.init(io, allocator, environment.clipboard),
            .dock = DockSource.init(io, allocator, environment.launcher),
            .theme = ThemeSource.init(io, allocator, environment.theme),
            .wallpaper = WallpaperSource.init(io, allocator, environment.wallpaper, environment.theme),
            .screenshot = screenshot_source.ScreenshotSource.init(io, allocator, screenshotEnvironment(environment)),
            .settings = SettingsSource.init(io, allocator),
        };
    }

    /// Opens or closes every source to match `config`.
    pub fn sync(self: *Sources, config: *const schema.Config) void {
        inline for (field_names) |name| @field(self, name).sync(config);
    }

    /// Closes every source.
    pub fn close(self: *Sources) void {
        inline for (field_names) |name| @field(self, name).close();
    }

    /// Fills every source's slots and returns the shortest timeout any
    /// source asked for.
    pub fn setPollFds(self: *Sources, slots: *[slot_count]posix.pollfd) i32 {
        var timeout_ms = poll_slot.wait_forever;
        inline for (field_names) |name| {
            const own_slots = slots[comptime firstSlot(name)..][0..@FieldType(Sources, name).slot_count];
            timeout_ms = poll_slot.shorterTimeout(timeout_ms, @field(self, name).setPollFds(own_slots));
        }
        return timeout_ms;
    }

    /// Lets every source handle its ready slots and shows the bars the
    /// state of each source that changed.
    pub fn process(self: *Sources, slots: *const [slot_count]posix.pollfd, bars: *BarSet) void {
        inline for (field_names) |name| {
            const own_slots = slots[comptime firstSlot(name)..][0..@FieldType(Sources, name).slot_count];
            if (@field(self, name).process(own_slots)) @field(self, name).show(bars);
        }
        // The audio source runs before the OSD, which needs what it saw.
        if (self.audio.level_changed) {
            self.audio.level_changed = false;
            if (self.osd.observeVolume(self.audio.reading)) self.osd.show(bars);
        }
        // An open overview lists the windows again when Mango's tags change.
        if (self.mango.state_changed) {
            self.mango.state_changed = false;
            if (self.overview.refresh(self.mango.watchedState())) self.overview.show(bars);
        }
    }

    /// Runs `lock` and returns the reply line. The launcher, the power menu,
    /// the control centre and the overview close first, as the lock screen
    /// needs the keyboard.
    pub fn lockScreen(self: *Sources, bars: *BarSet) []const u8 {
        _ = self.controls.reply("hide");
        self.controls.show(bars);
        _ = self.launcher.reply("hide");
        self.launcher.show(bars);
        _ = self.power.reply("hide");
        self.power.show(bars);
        _ = self.overview.reply("hide", null);
        self.overview.show(bars);
        _ = self.settings.reply("hide", null);
        self.settings.show(bars);
        return self.lock.lock(bars);
    }

    /// Passes on what the power menu asked of the lock screen, if anything.
    /// With `lock_before_suspend` the suspend waits for the lock, or runs at
    /// once when the lock cannot start.
    pub fn followPowerMenu(self: *Sources, bars: *BarSet) void {
        const request = self.power.takeLockRequest() orelse return;
        if (request == .lock_then_suspend) self.lock.suspendWhenLocked();
        _ = self.lockScreen(bars);
        if (self.lock.isActive()) return;
        if (request == .lock_then_suspend) power_actions.suspendSession();
        self.lock.suspend_once_locked = false;
    }

    /// Carries out what the control centre asked for: the power menu (the
    /// panel has closed already), its controls' requests, and the data
    /// readers it needs while open, which the sources that own them open or
    /// close. While open it also hands the panel what the readers know now.
    /// `config` is the current config the readers also follow.
    pub fn followControls(self: *Sources, bars: *BarSet, config: *const schema.Config) void {
        if (self.controls.takePowerMenuRequest()) {
            _ = self.power.reply("show");
            self.power.show(bars);
        }
        if (self.controls.takeSettingsRequest()) {
            self.settings.open();
            self.settings.show(bars);
        }
        while (self.controls.nextAction()) |action| self.carryOutControl(action, bars, config);
        if (self.controls.takeDemandChange()) |demand| self.shareDemand(demand, bars, config);
        if (!self.controls.isOpen()) return;
        if (self.controls.setData(self.controlsData(bars))) self.controls.show(bars);
    }

    // Opens or closes the readers the open panel needs.
    fn shareDemand(self: *Sources, demand: Demand, bars: *BarSet, config: *const schema.Config) void {
        self.system.wantForControls(demand, config);
        self.audio.wantForControls(demand.audio, config);
        self.music.wantForControls(demand.music, config);
        self.osd.wantForControls(demand.brightness, config);
        self.system.show(bars);
        self.audio.show(bars);
        self.music.show(bars);
        self.osd.show(bars);
    }

    // What the readers know that the panel's sections show.
    fn controlsData(self: *const Sources, bars: *BarSet) panel_data.Data {
        var data = panel_data.Data{};
        self.system.fillControlsData(&data);
        self.notifications.fillControlsData(&data.notifications);
        data.audio = self.audio.reading;
        data.brightness = self.osd.brightness_percent;
        data.music = self.music.currentReading();
        const wants_idle = self.controls.centre.settings.toggles.contains(.idle_inhibit);
        data.idle_inhibit_available = wants_idle and bars.overlays.idle_inhibitor.isAvailable(bars.connection);
        data.idle_inhibit_on = bars.overlays.idle_inhibitor.isOn();
        return data;
    }

    // Hands one request from a control to the source that owns the thing.
    fn carryOutControl(self: *Sources, action: ControlAction, bars: *BarSet, config: *const schema.Config) void {
        switch (action) {
            .set_wifi => |on| {
                logToggle("wifi", on);
                self.system.setWifiEnabled(on);
            },
            .set_bluetooth => |on| {
                logToggle("bluetooth", on);
                self.system.setBluetoothPower(on);
            },
            .set_dnd => |on| {
                logToggle("dnd", on);
                self.notifications.setDnd(on);
            },
            .set_idle_inhibit => |on| {
                logToggle("idle_inhibit", on);
                bars.overlays.idle_inhibitor.set(bars.allocator, bars.connection, on);
            },
            .set_volume => |percent| {
                std.log.info("controls: set volume {d}", .{percent});
                self.audio.setVolume(percent);
            },
            .toggle_mute => self.audio.toggleMute(),
            .set_brightness => |percent| self.controls.setBrightness(&config.osd, percent),
            .join_access_point => |index| self.system.activateAccessPoint(index),
            .toggle_bluetooth_device => |index| self.system.toggleBluetoothDevice(index),
            .music => |control| self.music.send(control),
            .pick_notification => |id| self.notifications.pickFromHistory(id),
            .clear_notifications => self.notifications.clearHistory(),
        }
    }

    /// Serves pastes of a screenshot, then copies and announces one that
    /// was just saved.
    pub fn followScreenshot(self: *Sources) void {
        self.screenshot.followCompositor();
        self.screenshot.share(&self.clipboard, &self.notifications);
    }

    /// Shows the bars every source's state, as rebuilt bars start empty.
    pub fn show(self: *const Sources, bars: *BarSet) void {
        inline for (field_names) |name| @field(self, name).show(bars);
    }
};

test "the slots of the sources do not overlap" {
    try std.testing.expectEqual(@as(usize, 0), Sources.firstSlot("mango"));
    try std.testing.expectEqual(MangoSource.slot_count, Sources.firstSlot("clock"));
    try std.testing.expectEqual(Sources.slot_count, Sources.firstSlot("settings") + SettingsSource.slot_count);
    try std.testing.expectEqual(Sources.firstSlot("wallpaper"), Sources.firstSlot("theme") + ThemeSource.slot_count);
}

test "a config without optional modules waits forever on unused slots" {
    var sources = Sources.init(std.testing.io, std.testing.allocator, .{});
    defer sources.close();
    var config = schema.Config{};
    config.bar.left = .{};
    config.bar.center = .{};
    config.bar.right = .{};
    var slots: [Sources.slot_count]posix.pollfd = @splat(poll_slot.empty);

    sources.sync(&config);

    try std.testing.expectEqual(poll_slot.wait_forever, sources.setPollFds(&slots));
    for (slots) |slot| try std.testing.expectEqual(poll_slot.unused_fd, slot.fd);
}
