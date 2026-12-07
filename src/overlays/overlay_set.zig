// SPDX-License-Identifier: GPL-3.0-or-later
//! The on-demand overlay surfaces of the shell (notification popups, the
//! volume display, the launcher, the power menu, the overview, the lock
//! screen, the control centre, the dock and the settings window), one
//! small field each. The bar set owns
//! one of these so that a new overlay adds a field here, not to the bars.
//! The popout card stays with the bars because it draws the bars' data.

const std = @import("std");
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const Font = @import("../text/font.zig").Font;
const FontLibrary = @import("../text/font_face.zig").FontLibrary;
const icon_policy = @import("../bar/icon_policy.zig");
const bar_icon_pixel_size = @import("../bar/bar.zig").icon_pixel_size;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Connection = @import("../wayland/connection.zig").Connection;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const popup_stack = @import("../notifications/popup_stack.zig");
const osd_panel = @import("../osd/osd_panel.zig");
const osd_model = @import("../osd/osd_model.zig");
const launcher_panel = @import("../launcher/launcher_panel.zig");
const LauncherView = @import("../launcher/launcher_painter.zig").View;
const clipboard_panel = @import("../clipboard/clipboard_panel.zig");
const ClipboardView = @import("../clipboard/picker.zig").View;
const power_panel = @import("../power/power_panel.zig");
const PowerView = @import("../power/power_painter.zig").View;
const lock_panel = @import("../lock/lock_panel.zig");
const prompt_panel = @import("../prompt/prompt_panel.zig");
const PromptView = @import("../prompt/prompt_painter.zig").View;
const overview_panel = @import("../overview/overview_panel.zig");
const OverviewView = @import("../overview/overview_painter.zig").View;
const IdleInhibitor = @import("../wayland/idle_inhibitor.zig").IdleInhibitor;
const controls_panel = @import("../controls/controls_panel.zig");
const ControlsView = @import("../controls/sections/section_content.zig").View;
const dock_panel = @import("../dock/dock_panel.zig");
const desktop_clock_panel = @import("../desktop/desktop_clock_panel.zig");
const wallpaper_panel = @import("../wallpaper/wallpaper_panel.zig");
const screenshot_overlay = @import("../screenshot/screenshot_overlay.zig");
const ScreenshotSession = @import("../screenshot/screenshot_session.zig").Session;
const settings_panel = @import("../settings/settings_panel.zig");
const SettingsView = @import("../settings/settings_window.zig").View;

// `old` when it is no longer the surface now shown, else null.
fn goneUnless(old: ?SurfaceId, now: ?SurfaceId) ?SurfaceId {
    const was = old orelse return null;
    const current = now orelse return was;
    return if (current == was) null else was;
}

/// The overlays; each holds a surface only while it is shown.
pub const OverlaySet = struct {
    /// What the overlays need to open their own icon font when the bars have none.
    pub const IconContext = struct {
        library: FontLibrary,
        bars_have_icons: bool,
        /// The configured icon font family.
        family: []const u8,
    };

    notifications: popup_stack.PopupStack = .{},
    /// The volume and brightness display.
    osd: osd_panel.Panel = .{},
    /// The app launcher; it also holds the keyboard while shown.
    launcher: launcher_panel.Panel = .{},
    /// The clipboard history panel; it also holds the keyboard while shown.
    clipboard: clipboard_panel.Panel = .{},
    /// The power menu; it also holds the keyboard while shown.
    power: power_panel.Panel = .{},
    /// The overview of tags and windows; it also holds the keyboard while shown.
    overview: overview_panel.Panel = .{},
    /// The lock screen: the session lock and a surface per monitor; it also
    /// holds the keyboard while locked.
    lock: lock_panel.Panel = .{},
    /// The password prompt of the polkit agent and the keyring prompter; it
    /// also holds the keyboard while shown.
    prompt: prompt_panel.Panel = .{},
    /// The control centre; it also holds the keyboard while shown.
    controls: controls_panel.Panel = .{},
    /// The dock, its trigger strip, tooltip and menu; see `dock_source.zig`.
    dock: dock_panel.Panel = .{},
    /// The clock on the desktop, under the windows; see `clock_source.zig`.
    desktop_clock: desktop_clock_panel.Panel = .{},
    /// The wallpaper, on the background layer; see `wallpaper_source.zig`.
    wallpaper: wallpaper_panel.Panel = .{},
    /// The screenshot tool's frozen screen, one surface per output; it also
    /// holds the keyboard while shown.
    screenshot: screenshot_overlay.Panel = .{},
    /// The settings window; it also holds the keyboard while shown.
    settings: settings_panel.Panel = .{},
    /// The control centre's idle inhibit toggle: a 1x1 surface while on.
    idle_inhibitor: IdleInhibitor = .{},
    /// The icon font for the launcher's and power menu's icons when the bars
    /// have none open; owned here, opened when one of them shows.
    overlay_icons: ?IconSet = null,

    /// Removes every overlay from the screen and frees what they hold.
    pub fn deinit(self: *OverlaySet) void {
        self.notifications.deinit();
        self.osd.deinit();
        self.launcher.deinit();
        self.clipboard.deinit();
        self.power.deinit();
        self.overview.deinit();
        self.lock.deinit();
        self.prompt.deinit();
        self.controls.deinit();
        self.idle_inhibitor.deinit();
        self.dock.deinit();
        self.desktop_clock.deinit();
        self.wallpaper.deinit();
        self.screenshot.deinit();
        self.settings.deinit();
        self.closeIcons();
    }

    /// Animation frames the overlays have drawn, for the exit log.
    pub fn frameCount(self: *const OverlaySet) u64 {
        return self.notifications.frameCount() + self.osd.frameCount() + self.launcher.frameCount() + self.clipboard.frameCount() + self.power.frameCount() + self.overview.frameCount() + self.lock.frameCount() + self.controls.frameCount() + self.dock.frameCount();
    }

    /// Repaints every shown overlay on the next `update`, for a new palette.
    pub fn markDirty(self: *OverlaySet) void {
        self.notifications.markDirty();
        self.osd.markDirty();
        self.launcher.markDirty();
        self.clipboard.markDirty();
        self.power.markDirty();
        self.overview.markDirty();
        self.lock.markDirty();
        self.prompt.markDirty();
        self.controls.markDirty();
        self.dock.markDirty();
        self.desktop_clock.markDirty();
        self.screenshot.markDirty();
        self.settings.markDirty();
    }

    /// Draws the overlays that need it. `bar_icons` is the bars' icon font;
    /// the launcher and power menu fall back to their own.
    pub fn update(self: *OverlaySet, font: *Font, bar_icons: ?IconSet, palette: *const theme.Palette) !void {
        try self.notifications.update(font, bar_icons, palette);
        try self.osd.update(font, bar_icons, palette);
        try self.launcher.update(font, bar_icons orelse self.overlay_icons, palette);
        try self.clipboard.update(font, bar_icons orelse self.overlay_icons, palette);
        try self.power.update(font, bar_icons orelse self.overlay_icons, palette);
        try self.overview.update(font, bar_icons, palette);
        try self.lock.update(font, palette);
        try self.prompt.update(font, bar_icons orelse self.overlay_icons, palette);
        try self.controls.update(font, bar_icons orelse self.overlay_icons, palette);
        try self.idle_inhibitor.update();
        try self.dock.update(font, palette);
        try self.desktop_clock.update(palette);
        try self.wallpaper.update(palette);
        try self.screenshot.update(font, palette);
        try self.settings.update(font, bar_icons, palette);
    }

    /// Shows the notification popups. Returns the id of the surface that was
    /// destroyed in the process (so the caller can let go of the pointer),
    /// or null when the surface stayed.
    pub fn showNotifications(
        self: *OverlaySet,
        allocator: std.mem.Allocator,
        connection: *const Connection,
        font: *Font,
        popups: popup_stack.Popups,
        animation: schema.Animation,
    ) ?SurfaceId {
        const old = self.notifications.surfaceId() orelse {
            self.notifications.show(allocator, connection, font, popups, animation);
            return null;
        };
        self.notifications.show(allocator, connection, font, popups, animation);
        return if (self.notifications.isSurface(old)) null else old;
    }

    /// Shows the volume or brightness panel, or hides it when null.
    pub fn showOsd(
        self: *OverlaySet,
        allocator: std.mem.Allocator,
        connection: *const Connection,
        display: ?osd_model.Display,
        position: schema.OsdPosition,
        animation: schema.Animation,
    ) void {
        self.osd.show(allocator, connection, display, position, animation);
    }

    /// Shows the launcher's `view`, or hides it when null. Returns the id of
    /// a destroyed surface, like `showNotifications`.
    pub fn showLauncher(
        self: *OverlaySet,
        allocator: std.mem.Allocator,
        connection: *const Connection,
        view: ?LauncherView,
        animation: schema.Animation,
        icons: IconContext,
    ) ?SurfaceId {
        if (view != null) self.openIcons(allocator, icons);
        const old = self.launcher.surfaceId();
        self.launcher.show(allocator, connection, view, animation);
        self.closeIconsWhenIdle();
        const was = old orelse return null;
        return if (self.launcher.isSurface(was)) null else was;
    }

    /// Shows the clipboard panel's `view`, or hides it when null. Returns the
    /// id of a destroyed surface, like `showNotifications`.
    pub fn showClipboard(
        self: *OverlaySet,
        allocator: std.mem.Allocator,
        connection: *const Connection,
        view: ?ClipboardView,
        animation: schema.Animation,
        icons: IconContext,
    ) ?SurfaceId {
        if (view != null) self.openIcons(allocator, icons);
        const old = self.clipboard.surfaceId();
        self.clipboard.show(allocator, connection, view, animation);
        self.closeIconsWhenIdle();
        const was = old orelse return null;
        return if (self.clipboard.isSurface(was)) null else was;
    }

    /// Shows the power menu's `view`, or hides it when null. Returns the id
    /// of a destroyed surface, like `showNotifications`.
    pub fn showPower(
        self: *OverlaySet,
        allocator: std.mem.Allocator,
        connection: *const Connection,
        view: ?PowerView,
        animation: schema.Animation,
        icons: IconContext,
    ) ?SurfaceId {
        if (view != null) self.openIcons(allocator, icons);
        const old = self.power.surfaceId();
        self.power.show(allocator, connection, view, animation);
        self.closeIconsWhenIdle();
        const was = old orelse return null;
        return if (self.power.isSurface(was)) null else was;
    }

    /// Shows the password prompt's `view`, or hides it when null. Returns
    /// the id of a destroyed surface, like `showNotifications`.
    pub fn showPrompt(
        self: *OverlaySet,
        allocator: std.mem.Allocator,
        connection: *const Connection,
        view: ?PromptView,
        icons: IconContext,
    ) ?SurfaceId {
        if (view != null) self.openIcons(allocator, icons);
        const old = self.prompt.surfaceId();
        self.prompt.show(allocator, connection, view);
        self.closeIconsWhenIdle();
        const was = old orelse return null;
        return if (self.prompt.isSurface(was)) null else was;
    }

    /// Shows the control centre's `view`, or hides it when null. Returns the
    /// id of a destroyed surface, like `showNotifications`; the backdrop's
    /// id is enough, as the pointer is let go from either.
    pub fn showControls(
        self: *OverlaySet,
        allocator: std.mem.Allocator,
        connection: *const Connection,
        view: ?ControlsView,
        animation: schema.Animation,
        icons: IconContext,
    ) [2]?SurfaceId {
        if (view != null) self.openIcons(allocator, icons);
        const old_panel = self.controls.surfaceId();
        const old_backdrop = self.controls.backdropId();
        self.controls.show(allocator, connection, view, animation);
        self.closeIconsWhenIdle();
        return .{ goneUnless(old_panel, self.controls.surfaceId()), goneUnless(old_backdrop, self.controls.backdropId()) };
    }

    /// Shows the overview's `view` on the output named `monitor`, or hides
    /// it when null. Returns the id of a destroyed surface, like
    /// `showNotifications`.
    pub fn showOverview(
        self: *OverlaySet,
        allocator: std.mem.Allocator,
        connection: *const Connection,
        view: ?OverviewView,
        monitor: []const u8,
        animation: schema.Animation,
    ) ?SurfaceId {
        const old = self.overview.surfaceId();
        self.overview.show(allocator, connection, view, monitor, animation);
        const was = old orelse return null;
        return if (self.overview.isSurface(was)) null else was;
    }

    /// Shows the settings window's `view`, or hides it when null. Returns
    /// the id of a destroyed surface, like `showNotifications`.
    pub fn showSettings(self: *OverlaySet, allocator: std.mem.Allocator, connection: *const Connection, view: ?SettingsView) ?SurfaceId {
        const old = self.settings.surfaceId();
        self.settings.show(allocator, connection, view);
        return goneUnless(old, self.settings.surfaceId());
    }

    /// Shows the open screenshot `session`, or hides the overlay when null.
    /// The session must outlive the show; hide before freeing it.
    pub fn showScreenshot(self: *OverlaySet, allocator: std.mem.Allocator, connection: *const Connection, session: ?*const ScreenshotSession) void {
        self.screenshot.show(allocator, connection, session);
    }

    // Opens the overlays' own icon font unless the bars have one or it is
    // already open. A font that cannot be used is logged here, once per show.
    fn openIcons(self: *OverlaySet, allocator: std.mem.Allocator, icons: IconContext) void {
        if (!icon_policy.launcherNeedsOwnIcons(icons.bars_have_icons, self.overlay_icons != null)) return;
        self.overlay_icons = IconSet.open(allocator, icons.library, icons.family, bar_icon_pixel_size) catch |err| {
            std.log.warn("overlays: cannot use icon font \"{s}\" ({s})", .{ icons.family, @errorName(err) });
            return;
        };
    }

    // Nothing needs the overlays' own icon font once both surfaces are gone.
    fn closeIconsWhenIdle(self: *OverlaySet) void {
        if (self.launcher.surfaceId() != null or self.power.surfaceId() != null or self.clipboard.surfaceId() != null) return;
        if (self.controls.surfaceId() != null or self.prompt.surfaceId() != null) return;
        self.closeIcons();
    }

    /// Frees the overlays' own icon font, if open.
    pub fn closeIcons(self: *OverlaySet) void {
        if (self.overlay_icons) |icons| icons.close();
        self.overlay_icons = null;
    }
};

test "a new set shows nothing and has drawn no frames" {
    var set: OverlaySet = .{};
    defer set.deinit();
    try std.testing.expectEqual(@as(u64, 0), set.frameCount());
    try std.testing.expect(set.launcher.surfaceId() == null);
    try std.testing.expect(set.power.surfaceId() == null);
    try std.testing.expect(set.overlay_icons == null);
    try std.testing.expect(set.controls.surfaceId() == null);
    try std.testing.expect(set.settings.surfaceId() == null);
}

test "a surface counts as gone only when it changed or went" {
    const first: SurfaceId = @fromBackingInt(@intCast(1));
    const second: SurfaceId = @fromBackingInt(@intCast(2));
    try std.testing.expectEqual(@as(?SurfaceId, null), goneUnless(null, first));
    try std.testing.expectEqual(@as(?SurfaceId, null), goneUnless(first, first));
    try std.testing.expectEqual(@as(?SurfaceId, first), goneUnless(first, second));
    try std.testing.expectEqual(@as(?SurfaceId, first), goneUnless(first, null));
}
