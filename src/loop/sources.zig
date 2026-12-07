// SPDX-License-Identifier: GPL-3.0-or-later
//! The optional sources and features the loop follows, kept in one table so
//! the loop handles them all the same way. Sources (Mango, the clock, the
//! tray, the system-bus indicators, audio, music, the OSD, notifications, the
//! password prompt with its polkit agent and keyring prompter, the popouts,
//! the lock screen, the clipboard, the palette file, the wallpaper, the
//! screenshot tool) have file descriptors to poll. Features (the launcher,
//! the power menu, the control centre, the overview, the settings window)
//! have nothing to poll: they only answer commands, keys and clicks.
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
//! A feature has only `sync`, `close` and `show`: it has no `slot_count`,
//! `setPollFds` or `process`, and the table skips those for it. Either may
//! also have, and the table calls them only where they exist:
//!   `attach(connection)`     - keep the compositor connection, before the
//!                              first `sync`,
//!   `followCompositor(bars)` - take what the compositor said since the
//!                              last turn,
//!   `leaveRequests(router)`  - leave requests for other sources (see
//!                              request_delivery.zig); sources never call
//!                              each other.
//! Adding a source or feature means writing that file and adding a field
//! to `Sources`.

const std = @import("std");
const posix = std.posix;
const Connection = @import("../wayland/connection.zig").Connection;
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
const OverlayRoutes = @import("overlay_routes.zig").OverlayRoutes;
const PromptSource = @import("prompt_source.zig").PromptSource;
const OsdSource = @import("osd_source.zig").OsdSource;
const LauncherFeature = @import("launcher_feature.zig").LauncherFeature;
const PowerFeature = @import("power_feature.zig").PowerFeature;
const ControlsFeature = @import("controls_feature.zig").ControlsFeature;
const LockSource = @import("lock_source.zig").LockSource;
const OverviewFeature = @import("overview_feature.zig").OverviewFeature;
const ClipboardSource = @import("clipboard_source.zig").ClipboardSource;
const DockSource = @import("dock_source.zig").DockSource;
const SettingsFeature = @import("settings_feature.zig").SettingsFeature;
const clipboard_module = @import("../clipboard/clipboard.zig");
const power_actions = @import("../power/power_actions.zig");
const launcher_module = @import("../launcher/launcher.zig");
const ThemeSource = @import("theme_source.zig").ThemeSource;
const WallpaperSource = @import("wallpaper_source.zig").WallpaperSource;
const screenshot_source = @import("screenshot_source.zig");
const wallpaper_state = @import("../wallpaper/wallpaper_state.zig");
const colors_path = @import("../theme_file/colors_path.zig");
const tray_service = @import("../tray/tray_service.zig");
const RequestRouter = @import("request_router.zig").RequestRouter;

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
    /// The config file the settings window writes; null when there is
    /// none. Must outlive the sources.
    config_file: ?[]const u8 = null,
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
    prompt: PromptSource,
    popout: PopoutSource,
    osd: OsdSource,
    launcher: LauncherFeature,
    power: PowerFeature,
    controls: ControlsFeature,
    overview: OverviewFeature,
    lock: LockSource,
    clipboard: ClipboardSource,
    dock: DockSource,
    theme: ThemeSource,
    wallpaper: WallpaperSource,
    screenshot: screenshot_source.ScreenshotSource,
    settings: SettingsFeature,

    const field_names = @typeInfo(Sources).@"struct".field_names;

    /// Poll slots all sources need together.
    pub const slot_count = countSlots();

    // A feature has no `slot_count`: it owns nothing to poll.
    fn slotsOf(comptime name: []const u8) usize {
        const Member = @FieldType(Sources, name);
        if (!@hasDecl(Member, "slot_count")) return 0;
        return Member.slot_count;
    }

    fn countSlots() usize {
        comptime var total: usize = 0;
        inline for (field_names) |name| total += slotsOf(name);
        return total;
    }

    /// Where a source's slots start within the sources' slots.
    fn firstSlot(comptime name: []const u8) usize {
        comptime var first: usize = 0;
        inline for (field_names) |other| {
            if (std.mem.eql(u8, other, name)) return first;
            first += comptime slotsOf(other);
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
            .prompt = PromptSource.init(io, allocator, environment.polkit, environment.keyring),
            .popout = .{},
            .osd = OsdSource.init(io),
            .launcher = LauncherFeature.init(io, allocator, environment.launcher),
            .power = PowerFeature.init(io, allocator, environment.power),
            .controls = ControlsFeature.init(io, allocator, environment.power.home),
            .overview = OverviewFeature.init(io, allocator, environment.mango_path, environment.launcher.apps),
            .lock = .{},
            .clipboard = ClipboardSource.init(io, allocator, environment.clipboard),
            .dock = DockSource.init(io, allocator, environment.launcher),
            .theme = ThemeSource.init(io, allocator, environment.theme),
            .wallpaper = WallpaperSource.init(io, allocator, environment.wallpaper, environment.theme),
            .screenshot = screenshot_source.ScreenshotSource.init(io, allocator, screenshotEnvironment(environment)),
            .settings = SettingsFeature.init(io, allocator, environment.config_file),
        };
    }

    /// Gives the compositor connection to the sources that use it; call
    /// before the first `sync`. `connection` must outlive the sources.
    pub fn attach(self: *Sources, connection: *Connection) void {
        inline for (field_names) |name| {
            if (comptime !@hasDecl(@FieldType(Sources, name), "attach")) continue;
            @field(self, name).attach(connection);
        }
    }

    /// Lets the sources that follow the compositor take what it said since
    /// the last turn.
    pub fn followCompositor(self: *Sources, bars: *BarSet) void {
        inline for (field_names) |name| {
            if (comptime !@hasDecl(@FieldType(Sources, name), "followCompositor")) continue;
            @field(self, name).followCompositor(bars);
        }
    }

    /// Draws the surfaces sources own outside the bars and overlays: the
    /// control centre's idle inhibitor. Call after the bars were drawn.
    pub fn drawOwnSurfaces(self: *Sources) !void {
        try self.controls.drawIdleInhibitor();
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
            if (comptime slotsOf(name) == 0) continue;
            const own_slots = slots[comptime firstSlot(name)..][0..comptime slotsOf(name)];
            timeout_ms = poll_slot.shorterTimeout(timeout_ms, @field(self, name).setPollFds(own_slots));
        }
        // The control centre polls nothing, but its uptime needs a wake-up.
        return poll_slot.shorterTimeout(timeout_ms, self.controls.uptimeTimeout());
    }

    /// Lets every source handle its ready slots and shows the bars the
    /// state of each source that changed.
    pub fn process(self: *Sources, slots: *const [slot_count]posix.pollfd, bars: *BarSet) void {
        inline for (field_names) |name| {
            if (comptime slotsOf(name) == 0) continue;
            const own_slots = slots[comptime firstSlot(name)..][0..comptime slotsOf(name)];
            if (@field(self, name).process(own_slots)) @field(self, name).show(bars);
        }
        if (self.controls.refreshUptimeWhenDue()) self.controls.show(bars);
    }

    /// Lets every source that asks others for something leave its requests
    /// in `router`; the request router delivers them (request_delivery.zig).
    pub fn leaveRequests(self: *Sources, router: *RequestRouter) void {
        inline for (field_names) |name| {
            if (comptime !@hasDecl(@FieldType(Sources, name), "leaveRequests")) continue;
            @field(self, name).leaveRequests(router);
        }
    }

    /// Runs `lock` and returns the reply line. Every keyboard overlay closes
    /// first, as the lock screen needs the keyboard; an open password prompt
    /// is cancelled, so its request fails and the caller may ask again.
    pub fn lockScreen(self: *Sources, bars: *BarSet) []const u8 {
        const routes = OverlayRoutes{ .sources = self, .bars = bars };
        routes.surfacesGone(bars.closeKeyboardOverlays());
        return self.lock.lock(bars);
    }

    /// Shows the bars every source's state, as rebuilt bars start empty.
    pub fn show(self: *const Sources, bars: *BarSet) void {
        inline for (field_names) |name| @field(self, name).show(bars);
    }
};

test "the slots of the sources do not overlap" {
    try std.testing.expectEqual(@as(usize, 0), Sources.firstSlot("mango"));
    try std.testing.expectEqual(MangoSource.slot_count, Sources.firstSlot("clock"));
    try std.testing.expectEqual(Sources.slot_count, Sources.firstSlot("screenshot") + screenshot_source.ScreenshotSource.slot_count);
    try std.testing.expectEqual(Sources.firstSlot("popout") + PopoutSource.slot_count, Sources.firstSlot("osd"));
    try std.testing.expectEqual(Sources.firstSlot("launcher"), Sources.firstSlot("osd") + OsdSource.slot_count);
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
