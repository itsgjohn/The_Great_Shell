// SPDX-License-Identifier: GPL-3.0-or-later
//! The bars of the shell, one per monitor. Main and the event loop share this
//! so that starting up and reloading the config build the bars the same way.

const std = @import("std");
const schema = @import("../config/schema.zig");
const Connection = @import("../wayland/connection.zig").Connection;
const Font = @import("../text/font.zig").Font;
const FontLibrary = @import("../text/font_face.zig").FontLibrary;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const bar_module = @import("bar.zig");
const bar_modules = @import("bar_modules.zig");
const Bar = bar_module.Bar;
const pointer = @import("../wayland/pointer.zig");
const MangoState = @import("../mango/mango_state.zig").MangoState;
const TrayEntry = @import("../tray/tray_icons.zig").Entry;
const battery_state = @import("../battery/battery_state.zig");
const audio_state = @import("../audio/audio_state.zig");
const network_state = @import("../network/network_state.zig");
const wifi_state = @import("../network/wifi_state.zig");
const bluetooth_state = @import("../bluetooth/bluetooth_state.zig");
const music_state = @import("../music/music_state.zig");
const Cover = @import("../music/cover_art.zig").Cover;
const theme = @import("../theme.zig");
const pointer_router = @import("pointer_router.zig");
const icon_policy = @import("icon_policy.zig");
const popout_kind = @import("../popout/popout_kind.zig");
const popout_surface = @import("../popout/popout_surface.zig");
const PopoutSurface = popout_surface.PopoutSurface;
const popout_control = @import("../popout/popout_control.zig");
const OverlaySet = @import("../overlays/overlay_set.zig").OverlaySet;
const Screen = @import("../overlays/overlay_screen.zig").Screen;
const decode = @import("../image/decode.zig");

/// What a pointer event asks the shell to do; see `pointer_router.zig`.
pub const PointerResult = pointer_router.PointerResult;
pub const PointerAction = pointer_router.PointerAction;

/// All bars now on screen. Empty when the config turns the bar off.
pub const BarSet = struct {
    allocator: std.mem.Allocator,
    /// For the overlays that read files (the wallpaper).
    io: std.Io,
    connection: *const Connection,
    /// Shared by all bars; the caller owns it.
    font: *Font,
    /// Opens the icon font; the caller owns it.
    library: FontLibrary,
    bars: std.ArrayList(Bar) = .empty,
    /// Shared by all bars and owned by the set. Open only while the config
    /// draws an icon, so the default config never loads an icon font.
    icons: ?IconSet = null,
    /// The family last tried for `icons`, so a font that failed is not tried
    /// (and warned about) again until the config names another one.
    icon_family: schema.Name = .{},
    /// The configured icon font, for the launcher when the bars use none.
    icon_font: schema.Name = .{},
    /// Where the pointer is; see `pointer_router.zig`.
    pointer: pointer_router.PointerState = .{},
    /// The open popout card; null while none is open.
    popout: ?PopoutSurface = null,
    /// Every overlay; sources reach it through `showOverlay`.
    overlays: OverlaySet = .{},
    /// The wifi details for the network card; they are not drawn on a bar.
    wifi: wifi_state.Details = .{},
    /// The bluetooth details for the bluetooth card; not drawn on a bar.
    bluetooth_details: bluetooth_state.Details = .{},
    /// The music card's cover picture, borrowed from the music source,
    /// which hands over a new one before it frees the old one.
    music_cover: Cover = .{},
    /// Copied from the config the bars were made with, for the card.
    bar_position: schema.BarPosition = .top,
    palette: theme.Palette = .{},
    animation: schema.Animation = .{},
    /// Animation frames drawn by cards already closed, for the exit log.
    animation_frames: u64 = 0,

    /// Makes an empty set. Call `rebuild` to show the bars, and `deinit` before
    /// closing `connection`, `font` and `library`.
    pub fn init(allocator: std.mem.Allocator, io: std.Io, connection: *const Connection, font: *Font, library: FontLibrary) BarSet {
        return .{ .allocator = allocator, .io = io, .connection = connection, .font = font, .library = library };
    }

    /// Removes every bar from the screen and frees the set.
    pub fn deinit(self: *BarSet) void {
        self.closePopout();
        self.countBarFrames();
        self.animation_frames += self.overlays.frameCount();
        self.overlays.deinit();
        destroyAll(self.bars.items);
        self.bars.deinit(self.allocator);
        if (self.icons) |icons| icons.close();
        // Shows the checks that a shell without animation asked for no frames.
        std.log.info("anim: {d} frames", .{self.animation_frames});
    }

    // Adds the animation frames of the bars about to go to the exit count.
    fn countBarFrames(self: *BarSet) void {
        for (self.bars.items) |*bar| self.animation_frames += bar.animator.frames;
    }

    /// Replaces the bars with new ones made from `config`: one per monitor, or
    /// none if the config turns the bar off. If a new bar cannot be made the
    /// old bars stay and the error is returned.
    pub fn rebuild(self: *BarSet, config: *const schema.Config) !void {
        // The old bars may still use the old icon set, so it is swapped only
        // once they are gone.
        const keep_icons = !icon_policy.iconsChange(self.icon_family.slice(), config);
        const icons = if (keep_icons) self.icons else self.openIcons(config);
        errdefer if (!keep_icons) closeIfOpen(icons);

        var fresh: std.ArrayList(Bar) = .empty;
        errdefer {
            destroyAll(fresh.items);
            fresh.deinit(self.allocator);
        }
        if (config.bar.enabled) try self.createInto(&fresh, icons, config);

        // The card belongs to an old bar, so it goes with them.
        self.closePopout();
        self.countBarFrames();
        destroyAll(self.bars.items);
        self.bars.deinit(self.allocator);
        self.bars = fresh;
        self.bar_position = config.bar.position;
        self.palette = config.theme.palette;
        self.animation = config.animation;
        // Reopened when the launcher or power menu next shows, from the new font setting.
        self.overlays.closeIcons();
        self.icon_font = config.theme.icon_font;
        // The old surfaces are gone; the compositor sends a new enter.
        self.pointer = .{};
        if (keep_icons) return;
        closeIfOpen(self.icons);
        self.icons = icons;
        self.icon_family = if (icon_policy.wantsIcons(config)) config.theme.icon_font else .{};
    }

    // Opens the icon font `config` asks for, or returns null when it asks for
    // none or the font cannot be used; that case is logged here, once.
    fn openIcons(self: *const BarSet, config: *const schema.Config) ?IconSet {
        if (!icon_policy.wantsIcons(config)) return null;
        const family = config.theme.icon_font.slice();
        return IconSet.open(self.allocator, self.library, family, bar_module.icon_pixel_size) catch |err| {
            std.log.warn("icons: cannot use \"{s}\" ({s}), drawing no icons", .{ family, @errorName(err) });
            return null;
        };
    }

    /// Switches the bars and the open card to `palette` and repaints them.
    pub fn showPalette(self: *BarSet, palette: theme.Palette) void {
        self.palette = palette;
        for (self.bars.items) |*bar| {
            bar.palette = palette;
            bar.dirty = true;
        }
        if (self.popout) |*card| card.dirty = true;
        self.overlays.markDirty();
    }

    /// Draws the bars and the card when the compositor asked or what they
    /// show changed.
    pub fn redraw(self: *BarSet) !void {
        for (self.bars.items) |*bar| try bar.redraw();
        try self.overlays.update(self.font, self.icons, &self.palette);
        const card = if (self.popout) |*open| open else return;
        card.show(popout_control.cardData(self, &self.bars.items[card.trigger.bar_index]));
        try card.update(self.font, self.icons, &self.palette);
        if (card.gone) self.closePopout();
    }

    /// Closes the open card, if any, and logs it.
    pub fn closePopout(self: *BarSet) void {
        var card = self.popout orelse return;
        // Destroyed surfaces get no leave event, so the pointer is let go here.
        if (self.pointer.surface == card.id()) self.pointer = .{};
        card.close();
        self.popout = null;
        self.animation_frames += card.animator.frames;
        std.log.info("popout: closed {s}", .{card.trigger.kind.name()});
    }

    /// The open card if `surface` is its surface, else null. A card that is
    /// rolling up takes no input.
    pub fn popoutUnder(self: *const BarSet, surface: pointer.SurfaceId) ?*const PopoutSurface {
        const card = if (self.popout) |*open| open else return null;
        if (card.closing) return null;
        return if (card.id() == surface) card else null;
    }

    /// The index of the bar whose surface is `surface`, or null.
    pub fn barIndexOf(self: *const BarSet, surface: pointer.SurfaceId) ?usize {
        for (self.bars.items, 0..) |*bar, index| {
            if (bar.id() == surface) return index;
        }
        return null;
    }

    /// Gives every bar the Mango state (null without Mango); bars whose
    /// tags or title changed repaint on the next `redraw`.
    pub fn showMango(self: *BarSet, state: ?*const MangoState) void {
        for (self.bars.items) |*bar| bar.showMango(state);
    }

    /// Hands `change` to every bar; bars whose module shows it differently
    /// repaint on the next `redraw`.
    pub fn update(self: *BarSet, change: bar_modules.Change) void {
        for (self.bars.items) |*bar| bar.update(change);
    }

    /// Gives every bar the tray icons (empty without a tray); bars that
    /// show the tray repaint on the next `redraw`.
    pub fn showTray(self: *BarSet, entries: []const TrayEntry) void {
        for (self.bars.items) |*bar| bar.showTray(entries);
    }

    /// Gives every bar the battery reading; bars that show the battery
    /// repaint on the next `redraw` when it changed.
    pub fn showBattery(self: *BarSet, reading: battery_state.Reading) void {
        for (self.bars.items) |*bar| bar.showBattery(reading);
    }

    /// Gives every bar the network reading; bars that show the network
    /// repaint on the next `redraw` when it changed.
    pub fn showNetwork(self: *BarSet, reading: network_state.Reading) void {
        for (self.bars.items) |*bar| bar.showNetwork(reading);
    }

    /// Keeps the wifi details the network card shows. Only the card uses
    /// them, so no bar needs to repaint.
    pub fn showWifi(self: *BarSet, details: wifi_state.Details) void {
        self.wifi = details;
    }

    /// Keeps the bluetooth details the bluetooth card shows.
    pub fn showBluetoothDetails(self: *BarSet, details: bluetooth_state.Details) void {
        self.bluetooth_details = details;
    }

    /// Gives every bar the bluetooth reading; bars that show bluetooth
    /// repaint on the next `redraw` when it changed.
    pub fn showBluetooth(self: *BarSet, reading: bluetooth_state.Reading) void {
        for (self.bars.items) |*bar| bar.showBluetooth(reading);
    }

    /// Gives every bar the audio reading; bars that show audio repaint on
    /// the next `redraw` when it changed.
    pub fn showAudio(self: *BarSet, reading: audio_state.Reading) void {
        for (self.bars.items) |*bar| bar.showAudio(reading);
    }

    /// Gives every bar the music reading and keeps the cover for the card;
    /// bars that show music repaint on the next `redraw` when it changed.
    pub fn showMusic(self: *BarSet, reading: music_state.Reading, cover: Cover) void {
        self.music_cover = cover;
        for (self.bars.items) |*bar| bar.showMusic(reading);
    }

    /// Hands `shown` to the overlay `which`; the overlay set makes, changes
    /// or removes its surfaces. See `OverlaySet.show`.
    pub fn showOverlay(self: *BarSet, comptime which: OverlaySet.Overlay, shown: anytype) void {
        self.overlays.show(which, self.lentToOverlays(), shown);
    }

    /// Closes every keyboard overlay but the lock screen and returns which
    /// were open; see `OverlaySet.closeKeyboardOverlays`.
    pub fn closeKeyboardOverlays(self: *BarSet) OverlaySet.Lost {
        return self.overlays.closeKeyboardOverlays(self.lentToOverlays());
    }

    /// Asks the compositor to lock and makes the lock surfaces; see
    /// `lock_panel.Panel.begin`.
    pub fn beginLock(self: *BarSet) !void {
        try self.overlays.beginLock(self.overlayScreen());
    }

    /// Hands the wallpaper `image`, the decoded file at `path`, so the next
    /// show need not decode it again. `image` must come from this set's
    /// allocator; the wallpaper owns it from here.
    pub fn stageWallpaper(self: *BarSet, path: []const u8, image: decode.Image) void {
        self.overlays.wallpaper.stage(path, image);
    }

    /// True when some output is named `name`.
    pub fn hasOutput(self: *const BarSet, name: []const u8) bool {
        for (0..self.connection.outputCount()) |index| {
            const known = self.connection.outputName(index) orelse continue;
            if (std.mem.eql(u8, known, name)) return true;
        }
        return false;
    }

    fn overlayScreen(self: *const BarSet) Screen {
        return .{
            .allocator = self.allocator,
            .io = self.io,
            .connection = self.connection,
            .font = self.font,
            .library = self.library,
            .animation = self.animation,
        };
    }

    // Without the bars' icon font the overlays open their own.
    fn lentToOverlays(self: *BarSet) OverlaySet.Lent {
        return .{
            .screen = self.overlayScreen(),
            .pointer = &self.pointer,
            .icons = .{ .library = self.library, .bars_have_icons = self.icons != null, .family = self.icon_font.slice() },
        };
    }

    /// Follows the pointer and returns what its event asks for.
    pub fn handlePointer(self: *BarSet, event: pointer.PointerEvent) PointerResult {
        return pointer_router.handle(self, event);
    }

    /// What the pointer is over, as the popout logic sees it.
    pub fn popoutTarget(self: *const BarSet) popout_kind.Target {
        return pointer_router.target(self);
    }

    /// True when bars were shown and the compositor has removed all of them.
    /// A set that holds no bars because the config wants none is not "gone".
    pub fn allGone(self: *const BarSet) bool {
        if (self.bars.items.len == 0) return false;
        for (self.bars.items) |*bar| {
            if (!bar.isClosed()) return false;
        }
        return true;
    }

    /// How many bars are shown.
    pub fn count(self: *const BarSet) usize {
        return self.bars.items.len;
    }

    fn createInto(
        self: *BarSet,
        list: *std.ArrayList(Bar),
        icons: ?IconSet,
        config: *const schema.Config,
    ) !void {
        // Reserved up front, so a created bar can always be stored.
        try list.ensureTotalCapacity(self.allocator, self.connection.outputCount());
        for (0..self.connection.outputCount()) |output_index| {
            const bar = try Bar.init(self.allocator, self.connection, output_index, self.font, icons, config);
            list.appendAssumeCapacity(bar);
        }
    }
};

fn closeIfOpen(icons: ?IconSet) void {
    if (icons) |open_icons| open_icons.close();
}

fn destroyAll(bars: []Bar) void {
    for (bars) |*bar| bar.deinit();
}

test "a set without bars is not gone" {
    var set: BarSet = .{ .allocator = std.testing.allocator, .io = std.testing.io, .connection = undefined, .font = undefined, .library = undefined };
    defer set.deinit();
    try std.testing.expect(!set.allGone());
    try std.testing.expectEqual(@as(usize, 0), set.count());
}

test "a disabled bar creates nothing" {
    var set: BarSet = .{ .allocator = std.testing.allocator, .io = std.testing.io, .connection = undefined, .font = undefined, .library = undefined };
    defer set.deinit();
    const config = schema.Config{ .bar = .{ .enabled = false } };
    try set.rebuild(&config);
    try std.testing.expectEqual(@as(usize, 0), set.count());
}
