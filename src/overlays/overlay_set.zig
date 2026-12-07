// SPDX-License-Identifier: GPL-3.0-or-later
//! The overlay set: every overlay surface of the shell (notification
//! popups, volume display, launcher, power menu, overview, lock screen,
//! control centre, dock, wallpaper, settings window and the rest), one
//! field each. It owns their lifetime: showing, the own icon font, redraw
//! and letting the pointer go from a surface that went. It also owns their
//! input: the one key-repeat timer, the key drain, surface loss and
//! pointer hit-testing (see `overlay_input.zig`). Sources hand it a view
//! through the bar set's `showOverlay`; a new overlay adds a field here,
//! not to the bars. The popout card stays with the bars because it draws
//! the bars' data.

const std = @import("std");
const theme = @import("../theme.zig");
const Font = @import("../text/font.zig").Font;
const FontLibrary = @import("../text/font_face.zig").FontLibrary;
const icon_policy = @import("../bar/icon_policy.zig");
const bar_icon_pixel_size = @import("../bar/bar.zig").icon_pixel_size;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const PointerState = @import("../bar/pointer_router.zig").PointerState;
const Screen = @import("overlay_screen.zig").Screen;
const KeyRepeat = @import("../wayland/key_repeat.zig").KeyRepeat;
const overlay_input = @import("overlay_input.zig");
const pointer_gesture = @import("pointer_gesture.zig");
const popup_stack = @import("../notifications/popup_stack.zig");
const osd_panel = @import("../osd/osd_panel.zig");
const launcher_panel = @import("../launcher/launcher_panel.zig");
const clipboard_panel = @import("../clipboard/clipboard_panel.zig");
const power_panel = @import("../power/power_panel.zig");
const lock_panel = @import("../lock/lock_panel.zig");
const prompt_panel = @import("../prompt/prompt_panel.zig");
const overview_panel = @import("../overview/overview_panel.zig");
const controls_panel = @import("../controls/controls_panel.zig");
const dock_panel = @import("../dock/dock_panel.zig");
const desktop_clock_panel = @import("../desktop/desktop_clock_panel.zig");
const wallpaper_panel = @import("../wallpaper/wallpaper_panel.zig");
const screenshot_overlay = @import("../screenshot/screenshot_overlay.zig");
const settings_panel = @import("../settings/settings_panel.zig");

/// The fields of `OverlaySet` that are not overlays.
const icon_font_field = "overlay_icons";
const key_repeat_field = "key_repeat";

/// The names of `Set`'s overlay fields, in field order. Every overlay
/// type has the same members (`deinit`, `markDirty`, `frameCount`,
/// `update`, `show(screen, view)`, `isSurface`, `uses_own_icon_font` and
/// `takes_keyboard`), so one `inline for` over these names reaches each
/// overlay and a new overlay needs only its field. Keyboard overlays add
/// `keyboardInUse`; overlays that take the pointer add `pointerInput`.
pub fn overlayNames(comptime Set: type) []const []const u8 {
    comptime {
        var names: []const []const u8 = &.{};
        for (@typeInfo(Set).@"struct".field_names) |name| {
            if (std.mem.eql(u8, name, icon_font_field)) continue;
            if (std.mem.eql(u8, name, key_repeat_field)) continue;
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

    /// Names one overlay field, for `show`.
    pub const Overlay = std.meta.FieldEnum(OverlaySet);
    /// The overlays whose surface the compositor closed; see `takeLost`.
    pub const Lost = overlay_input.LostSurfaces(OverlaySet);

    /// What the bar set lends the overlay set for one show.
    pub const Lent = struct {
        screen: Screen,
        /// Lets go of a surface that the show destroyed.
        pointer: *PointerState,
        icons: IconContext,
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
    /// The one key-repeat timer, lent to the keyboard of the keyboard
    /// overlay that is shown; open only while one is.
    key_repeat: ?KeyRepeat = null,

    /// Removes every overlay from the screen and frees what they hold.
    pub fn deinit(self: *OverlaySet) void {
        inline for (overlay_names) |name| @field(self, name).deinit();
        self.closeIcons();
        self.closeKeyRepeatWhenIdle();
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
        // An overlay the compositor closed has dropped its keyboard.
        self.closeKeyRepeatWhenIdle();
    }

    /// Hands `shown`, the one value the overlay's own `show` takes (mostly
    /// its view, null to hide), to the overlay `which`; only the overlay set
    /// makes, changes or removes overlay surfaces. An overlay that draws
    /// from the set's own icon font gets it opened first, and it closes once
    /// no such overlay is shown. `which` cannot be `overlay_icons`.
    pub fn show(self: *OverlaySet, comptime which: Overlay, lent: Lent, shown: anytype) void {
        const name = @tagName(which);
        const uses_icons = @FieldType(OverlaySet, name).uses_own_icon_font;
        const takes_keyboard = @FieldType(OverlaySet, name).takes_keyboard;
        if (comptime uses_icons) {
            if (shown != null) self.openIcons(lent.screen.allocator, lent.icons);
        }
        var screen = lent.screen;
        if (comptime takes_keyboard) {
            if (shown != null) self.openKeyRepeat();
            screen.key_repeat = self.keyRepeat();
        }
        overlay_input.showReleasing(&@field(self, name), screen, lent.pointer, shown);
        if (comptime uses_icons) self.closeIconsWhenIdle();
        if (comptime takes_keyboard) self.closeKeyRepeatWhenIdle();
    }

    /// Closes every keyboard overlay except the lock screen, as locking
    /// needs the keyboard, and returns which were open. Their owners must
    /// mark them closed too (`surfaceGone`); an open prompt cancels its
    /// request there.
    pub fn closeKeyboardOverlays(self: *OverlaySet, lent: Lent) Lost {
        const open = overlay_input.openKeyboardOverlays(self);
        inline for (overlay_names) |name| {
            if (comptime @FieldType(OverlaySet, name).takes_keyboard) {
                if (open.contains(@field(Overlay, name))) self.show(@field(Overlay, name), lent, null);
            }
        }
        return open;
    }

    /// Asks the compositor to lock and makes the lock surfaces and keyboard;
    /// see `lock_panel.Panel.begin`.
    pub fn beginLock(self: *OverlaySet, screen: Screen) !void {
        self.openKeyRepeat();
        defer self.closeKeyRepeatWhenIdle();
        var lock_screen = screen;
        lock_screen.key_repeat = self.keyRepeat();
        try self.lock.begin(lock_screen);
    }

    /// Hands every queued key to `handler.handleOverlayKey(key: OverlayKey)
    /// bool`; returns the overlays it answered true for, to show again.
    pub fn drainKeys(self: *OverlaySet, handler: anytype) overlay_input.ChangedByKeys {
        return overlay_input.drainKeys(self, handler);
    }

    /// The key-repeat timer to poll while a keyboard overlay has the
    /// keyboard, else null.
    pub fn keyRepeatFd(self: *const OverlaySet) ?std.posix.fd_t {
        if (overlay_input.keyboardHolder(self) == null) return null;
        const timer = self.key_repeat orelse return null;
        return timer.fd();
    }

    /// Queues the due key repeats into the keyboard that has the keyboard;
    /// call when `keyRepeatFd` is ready.
    pub fn handleKeyRepeat(self: *OverlaySet) void {
        overlay_input.repeatHeldKey(self);
    }

    /// What `gesture` at `at` means to the overlay under the pointer, or null.
    pub fn pointerInput(self: *const OverlaySet, at: pointer_gesture.PointerAt, gesture: pointer_gesture.Gesture) ?overlay_input.OverlayInput {
        return overlay_input.pointerInput(self, at, gesture);
    }

    /// The overlays whose surface the compositor closed since the last call.
    pub fn takeLost(self: *OverlaySet) Lost {
        return overlay_input.takeLost(self);
    }

    // Opens the key-repeat timer unless it is open. A timer that cannot be
    // opened is logged here; the overlay then gets no keyboard.
    fn openKeyRepeat(self: *OverlaySet) void {
        if (self.key_repeat != null) return;
        self.key_repeat = KeyRepeat.open() catch |err| {
            std.log.warn("overlays: no key repeat timer ({s})", .{@errorName(err)});
            return;
        };
    }

    fn keyRepeat(self: *OverlaySet) ?*KeyRepeat {
        return if (self.key_repeat) |*timer| timer else null;
    }

    // The timer is closed once no keyboard overlay has a keyboard open.
    fn closeKeyRepeatWhenIdle(self: *OverlaySet) void {
        if (overlay_input.keyboardHolder(self) != null) return;
        var timer = self.key_repeat orelse return;
        timer.close();
        self.key_repeat = null;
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

test "the set has fourteen overlays and the icon font and timer are not ones" {
    try std.testing.expectEqual(@as(usize, 14), OverlaySet.overlay_names.len);
    for (OverlaySet.overlay_names) |name| {
        try std.testing.expect(!std.mem.eql(u8, name, icon_font_field));
        try std.testing.expect(!std.mem.eql(u8, name, key_repeat_field));
    }
}

test "the key-repeat timer closes when no keyboard overlay is shown" {
    var set: OverlaySet = .{};
    defer set.deinit();
    set.openKeyRepeat();
    try std.testing.expect(set.key_repeat != null);
    set.closeKeyRepeatWhenIdle();
    try std.testing.expect(set.key_repeat == null);
}

test "a new set has no keyboard overlay to close for locking" {
    var set: OverlaySet = .{};
    defer set.deinit();
    try std.testing.expectEqual(@as(usize, 0), overlay_input.openKeyboardOverlays(&set).count());
}

test "every overlay can be shown and knows its surfaces" {
    inline for (OverlaySet.overlay_names) |name| {
        const Overlay = @FieldType(OverlaySet, name);
        try std.testing.expect(@hasDecl(Overlay, "show"));
        try std.testing.expect(@hasDecl(Overlay, "isSurface"));
    }
}
