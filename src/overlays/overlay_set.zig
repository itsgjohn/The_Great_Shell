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

/// The field of `OverlaySet` that is not an overlay.
const icon_font_field = "overlay_icons";

/// The names of `Set`'s overlay fields, in field order. Every overlay
/// type has the same members (`deinit`, `markDirty`, `frameCount`,
/// `update` and `uses_own_icon_font`), so one `inline for` over these
/// names reaches each overlay and a new overlay needs only its field.
fn overlayNames(comptime Set: type) []const []const u8 {
    comptime {
        var names: []const []const u8 = &.{};
        for (@typeInfo(Set).@"struct".field_names) |name| {
            if (std.mem.eql(u8, name, icon_font_field)) continue;
            names = names ++ .{name};
        }
        return names;
    }
}

// True while an overlay that draws from the set's own icon font is shown.
// Generic over the set so a test can use stand-in overlays.
fn ownIconsNeeded(set: anytype) bool {
    const Set = @TypeOf(set.*);
    inline for (comptime overlayNames(Set)) |name| {
        if (comptime @FieldType(Set, name).uses_own_icon_font) {
            if (@field(set, name).surfaceId() != null) return true;
        }
    }
    return false;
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

    const overlay_names = overlayNames(OverlaySet);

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
    /// The icon font for the launcher's and power menu's icons when the bars
    /// have none open; owned here, opened when one of them shows.
    overlay_icons: ?IconSet = null,

    /// Removes every overlay from the screen and frees what they hold.
    pub fn deinit(self: *OverlaySet) void {
        inline for (overlay_names) |name| @field(self, name).deinit();
        self.closeIcons();
    }

    /// Animation frames the overlays have drawn, for the exit log.
    pub fn frameCount(self: *const OverlaySet) u64 {
        var total: u64 = 0;
        inline for (overlay_names) |name| total += @field(self, name).frameCount();
        return total;
    }

    /// Repaints every shown overlay on the next `update`, for a new palette.
    pub fn markDirty(self: *OverlaySet) void {
        inline for (overlay_names) |name| @field(self, name).markDirty();
    }

    /// Draws the overlays that need it. `bar_icons` is the bars' icon font;
    /// the overlays that use the set's own icon font fall back to it.
    pub fn update(self: *OverlaySet, font: *Font, bar_icons: ?IconSet, palette: *const theme.Palette) !void {
        inline for (overlay_names) |name| {
            const icons = if (@FieldType(OverlaySet, name).uses_own_icon_font) bar_icons orelse self.overlay_icons else bar_icons;
            try @field(self, name).update(font, icons, palette);
        }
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

    // Nothing needs the overlays' own icon font once every overlay that uses
    // it is gone.
    fn closeIconsWhenIdle(self: *OverlaySet) void {
        if (ownIconsNeeded(self)) return;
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

// A stand-in overlay for the icon-font tests: shown or not, no Wayland.
fn FakeOverlay(comptime uses_icons: bool) type {
    return struct {
        pub const uses_own_icon_font = uses_icons;
        shown: bool = false,

        pub fn surfaceId(self: *const @This()) ?SurfaceId {
            return if (self.shown) @fromBackingInt(@intCast(1)) else null;
        }
    };
}

test "the own icon font is needed until the last overlay using it closes" {
    const FakeSet = struct {
        launcher: FakeOverlay(true) = .{},
        power: FakeOverlay(true) = .{},
        dock: FakeOverlay(false) = .{},
        overlay_icons: ?IconSet = null,
    };
    var set: FakeSet = .{};
    set.dock.shown = true;
    try std.testing.expect(!ownIconsNeeded(&set));
    set.launcher.shown = true;
    set.power.shown = true;
    try std.testing.expect(ownIconsNeeded(&set));
    set.launcher.shown = false;
    try std.testing.expect(ownIconsNeeded(&set));
    set.power.shown = false;
    try std.testing.expect(!ownIconsNeeded(&set));
}

test "the own icon font closes when no overlay using it is shown" {
    const test_family = "Material Icons";
    const library = try FontLibrary.init();
    defer library.deinit();
    var set: OverlaySet = .{};
    defer set.deinit();
    set.overlay_icons = IconSet.open(std.testing.allocator, library, test_family, bar_icon_pixel_size) catch |err| switch (err) {
        // The test font is an optional package; without it there is nothing to check.
        error.FamilyNotInstalled => return error.SkipZigTest,
        else => return err,
    };
    set.closeIconsWhenIdle();
    try std.testing.expect(set.overlay_icons == null);
}

test "markDirty reaches every overlay" {
    var set: OverlaySet = .{};
    defer set.deinit();
    set.markDirty();
    var reached: usize = 0;
    inline for (OverlaySet.overlay_names) |name| {
        // The wallpaper keeps no flag: it compares the palette on each update.
        if (@hasField(@FieldType(OverlaySet, name), "dirty")) {
            try std.testing.expect(@field(set, name).dirty);
            reached += 1;
        }
    }
    try std.testing.expectEqual(OverlaySet.overlay_names.len - 1, reached);
}

test "the set has fourteen overlays and the icon font is not one" {
    try std.testing.expectEqual(@as(usize, 14), OverlaySet.overlay_names.len);
    for (OverlaySet.overlay_names) |name| try std.testing.expect(!std.mem.eql(u8, name, icon_font_field));
}
