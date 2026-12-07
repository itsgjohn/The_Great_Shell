// SPDX-License-Identifier: GPL-3.0-or-later
//! The shape of `shell.conf` once it is read: one struct per section. The
//! field defaults are the default config, so `Config{}` is what the shell
//! runs with when there is no file. Nothing here owns memory.
//!
//! The section structs live in `schema/` by group (bar, appearance,
//! overlays, controls); this file gathers them under one name, so callers
//! only import `schema.zig`.

const std = @import("std");
const common = @import("schema/common.zig");
const bar = @import("schema/bar.zig");
const appearance = @import("schema/appearance.zig");
const overlays = @import("schema/overlays.zig");
const controls = @import("schema/controls.zig");
const dock = @import("schema/dock.zig");
const desktop_clock = @import("schema/desktop_clock.zig");
const wallpaper = @import("schema/wallpaper.zig");
const screenshot = @import("schema/screenshot.zig");

pub const max_name_length = common.max_name_length;
pub const max_path_length = common.max_path_length;
pub const Name = common.Name;
pub const Path = common.Path;
pub const Switch = common.Switch;

pub const max_bar_modules = bar.max_bar_modules;
pub const min_bar_height = bar.min_bar_height;
pub const max_bar_height = bar.max_bar_height;
pub const BarModule = bar.BarModule;
pub const BarPosition = bar.BarPosition;
pub const ModuleList = bar.ModuleList;
pub const Bar = bar.Bar;
pub const Clock = bar.Clock;
pub const Tray = bar.Tray;

pub const min_animation_duration_scale = appearance.min_animation_duration_scale;
pub const max_animation_duration_scale = appearance.max_animation_duration_scale;
pub const ThemeSource = appearance.ThemeSource;
pub const Animation = appearance.Animation;
pub const Theme = appearance.Theme;

pub const min_clipboard_entries = overlays.min_clipboard_entries;
pub const max_clipboard_entries = overlays.max_clipboard_entries;
pub const min_clipboard_entry_bytes = overlays.min_clipboard_entry_bytes;
pub const max_clipboard_entry_bytes = overlays.max_clipboard_entry_bytes;
pub const min_notification_timeout_ms = overlays.min_notification_timeout_ms;
pub const max_notification_timeout_ms = overlays.max_notification_timeout_ms;
pub const min_notification_popups = overlays.min_notification_popups;
pub const max_notification_popups = overlays.max_notification_popups;
pub const min_notification_history = overlays.min_notification_history;
pub const max_notification_history = overlays.max_notification_history;
pub const min_launcher_results = overlays.min_launcher_results;
pub const max_launcher_results = overlays.max_launcher_results;
pub const min_launcher_width = overlays.min_launcher_width;
pub const max_launcher_width = overlays.max_launcher_width;
pub const min_osd_timeout_ms = overlays.min_osd_timeout_ms;
pub const max_osd_timeout_ms = overlays.max_osd_timeout_ms;
pub const min_overview_columns = overlays.min_overview_columns;
pub const max_overview_columns = overlays.max_overview_columns;
pub const NotificationCorner = overlays.NotificationCorner;
pub const Notifications = overlays.Notifications;
pub const OsdPosition = overlays.OsdPosition;
pub const Osd = overlays.Osd;
pub const Launcher = overlays.Launcher;
pub const Power = overlays.Power;
pub const Lock = overlays.Lock;
pub const Polkit = overlays.Polkit;
pub const Overview = overlays.Overview;
pub const Clipboard = overlays.Clipboard;

pub const max_pinned_apps = dock.max_pinned;
pub const min_dock_icon_size = dock.min_icon_size;
pub const max_dock_icon_size = dock.max_icon_size;
pub const DockEdge = dock.DockEdge;
pub const PinList = dock.PinList;
pub const Dock = dock.Dock;

pub const min_clock_size = desktop_clock.min_clock_size;
pub const max_clock_size = desktop_clock.max_clock_size;
pub const max_clock_margin = desktop_clock.max_clock_margin;
pub const ClockFace = desktop_clock.ClockFace;
pub const ClockPosition = desktop_clock.ClockPosition;
pub const OutputList = desktop_clock.OutputList;
pub const DesktopClock = desktop_clock.DesktopClock;
pub const WallpaperFill = wallpaper.WallpaperFill;
pub const MatugenMode = wallpaper.MatugenMode;
pub const Wallpaper = wallpaper.Wallpaper;
pub const Screenshot = screenshot.Screenshot;

pub const min_controls_width = controls.min_controls_width;
pub const max_controls_width = controls.max_controls_width;
pub const ControlsSection = controls.ControlsSection;
pub const QuickToggle = controls.QuickToggle;
pub const ControlsEdge = controls.ControlsEdge;
pub const EnumList = controls.EnumList;
pub const SectionList = controls.SectionList;
pub const ToggleList = controls.ToggleList;
pub const Controls = controls.Controls;

/// The whole config. Default-on features come first, then opt-in ones.
pub const Config = struct {
    theme: Theme = .{},
    bar: Bar = .{},
    clock: Clock = .{},
    tray: Tray = .{},
    launcher: Launcher = .{},
    notifications: Notifications = .{},
    power: Power = .{},
    clipboard: Clipboard = .{},
    osd: Osd = .{},
    lock: Lock = .{},
    overview: Overview = .{},
    controls: Controls = .{},
    dock: Dock = .{},
    desktop_clock: DesktopClock = .{},
    wallpaper: Wallpaper = .{},
    polkit: Polkit = .{},
    /// The GNOME keyring prompter. Off: no bus name is claimed.
    keyring: Switch = .{},
    /// The shell's settings window and the `settings` commands. Off: they
    /// reply `disabled` and nothing is loaded.
    settings: Switch = .{},
    screenshot: Screenshot = .{},
    animation: Animation = .{},
};

test "the default config is light" {
    const config = Config{};
    try std.testing.expect(config.bar.enabled);
    try std.testing.expect(!config.launcher.enabled);
    try std.testing.expect(!config.osd.enabled);
    try std.testing.expect(!config.controls.enabled);
    try std.testing.expect(!config.animation.enabled);
    try std.testing.expect(!config.settings.enabled);
    try std.testing.expectEqual(@as(f32, 1.0), config.animation.duration_scale);
    try std.testing.expectEqual(@as(u32, 36), config.bar.height);
}

// The section files hold their own tests.
test {
    _ = common;
    _ = bar;
    _ = appearance;
    _ = overlays;
    _ = controls;
    _ = screenshot;
}
