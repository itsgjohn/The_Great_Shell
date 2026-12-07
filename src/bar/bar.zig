// SPDX-License-Identifier: GPL-3.0-or-later
//! The bar on one monitor: the modules the config puts in its left, center
//! and right areas, each area in a rounded pill. It keeps a copy of what it
//! shows (its Mango monitor's tags and title, the clock text, the tray
//! icons) and repaints only when one of those changes or the compositor asks.

const std = @import("std");
const theme = @import("../theme.zig");
const schema = @import("../config/schema.zig");
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Connection = @import("../wayland/connection.zig").Connection;
const layer_surface = @import("../wayland/layer_surface.zig");
const LayerSurface = layer_surface.LayerSurface;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const mango_state = @import("../mango/mango_state.zig");
const layout = @import("layout.zig");
const tags_module = @import("modules/tags.zig");
const clock_module = @import("modules/clock.zig");
const bar_modules = @import("bar_modules.zig");
const tray_module = @import("modules/tray.zig");
const controls_module = @import("modules/controls.zig");
const battery_state = @import("../battery/battery_state.zig");
const network_state = @import("../network/network_state.zig");
const bluetooth_state = @import("../bluetooth/bluetooth_state.zig");
const audio_state = @import("../audio/audio_state.zig");
const music_state = @import("../music/music_state.zig");
const TrayEntry = @import("../tray/tray_icons.zig").Entry;
const bar_painter = @import("bar_painter.zig");
const popout_kind = @import("../popout/popout_kind.zig");
const Animator = @import("../anim/animator.zig").Animator;
const HoverFade = @import("../anim/hover_fade.zig").HoverFade;
const Tween = @import("../anim/tween.zig").Tween;
const easing = @import("../anim/easing.zig");
const durations = @import("../anim/durations.zig");
const monotonic = @import("../anim/monotonic.zig");

/// The reference shell's name for its bar, so compositor rules still match.
const namespace = "ryoku-bar";
/// Text height in pixels; the caller opens the font at this size.
pub const text_pixel_size = 14;
/// Icon height in pixels; the caller opens the icon set at this size.
pub const icon_pixel_size = 18;

/// A popout trigger found under the pointer.
pub const PopoutHit = struct { kind: popout_kind.Kind, span: popout_kind.Span };

/// The bar on one monitor. Its fields belong to this file and to
/// `bar_painter.zig`; callers use the methods.
pub const Bar = struct {
    surface: *LayerSurface,
    /// Shared by all bars; the caller owns it.
    font: *Font,
    /// Shared by all bars and owned by the caller; null when no icon is drawn.
    icons: ?IconSet,
    icon_name: schema.Name,
    /// Height in pixels, copied from the config the bar was made with.
    height: u32,
    palette: theme.Palette,
    areas: [layout.area_count]schema.ModuleList,
    /// The output's name, which is also Mango's name for the monitor.
    output_name: mango_state.MonitorName,
    tags: [tags_module.slot_count]mango_state.Tag = @splat(.{}),
    title: mango_state.Title = .{},
    clock: clock_module.Clock = .{},
    /// Borrowed from the tray, which hands over new entries before it frees
    /// the old ones.
    tray_entries: []const TrayEntry = &.{},
    battery: battery_state.Reading = .{},
    network: network_state.Reading = .{},
    bluetooth: bluetooth_state.Reading = .{},
    audio: audio_state.Reading = .{},
    music: music_state.Reading = .{},
    buffers: BufferPair,
    /// Set when something shown changed; cleared once it is on screen.
    dirty: bool = true,
    /// Left edge of the tags module in the last paint, for clicks.
    tags_x: ?i32 = null,
    /// Left edge of the tray module in the last paint, for clicks.
    tray_x: ?i32 = null,
    /// Where the controls button was in the last paint, for clicks.
    controls_span: ?popout_kind.Span = null,
    /// Where each popout trigger was in the last paint, for hover and clicks.
    popout_spans: popout_kind.Spans = .initFill(null),
    animator: Animator,
    /// The active mark's position in tag slots while it slides to another
    /// tag; null when it rests (always, with animation off).
    tag_slide: ?Tween = null,
    /// The popout trigger module under the pointer, lit while hovered; the
    /// item number is the `popout_kind.Kind`'s.
    hover: HoverFade = .{},

    /// Asks for a bar on the monitor at `output_index`. It appears once
    /// `redraw` runs after the compositor has answered. The caller frees it
    /// with `deinit`, before closing `connection`, `font` and `icons`.
    pub fn init(
        allocator: std.mem.Allocator,
        connection: *const Connection,
        output_index: usize,
        font: *Font,
        icons: ?IconSet,
        config: *const schema.Config,
    ) !Bar {
        const height = config.bar.height;
        const surface = try LayerSurface.create(allocator, connection, output_index, .{
            .namespace = namespace,
            .height = height,
            .exclusive_zone = @intCast(height),
            .anchors = anchorsFor(config.bar.position),
        });
        return .{
            .buffers = BufferPair.init(allocator, connection, .solid),
            .surface = surface,
            .font = font,
            .icons = icons,
            .icon_name = config.bar.label_icon,
            .height = height,
            .animator = .{ .settings = config.animation, .surface_name = "bar" },
            .palette = config.theme.palette,
            .areas = .{ config.bar.left, config.bar.center, config.bar.right },
            .output_name = mango_state.MonitorName.of(connection.outputName(output_index) orelse ""),
        };
    }

    /// Removes the bar from the screen and frees what it owns.
    pub fn deinit(self: *Bar) void {
        // The surface goes first, so the buffers are no longer shown when freed.
        self.surface.destroy();
        self.buffers.deinit();
    }

    /// Returns whether the compositor has removed the bar.
    pub fn isClosed(self: *const Bar) bool {
        return self.surface.closed;
    }

    /// Returns the bar's width in pixels, which is its output's width, or
    /// null before the compositor has said.
    pub fn width(self: *const Bar) ?u32 {
        const size = self.surface.size() orelse return null;
        return size.width;
    }

    /// Returns the id pointer events use for this bar's surface.
    pub fn id(self: *const Bar) SurfaceId {
        return self.surface.id();
    }

    /// Takes the tags and title of this bar's monitor from `state` (null: no
    /// Mango, so empty tags and no title). Marks the bar for a repaint only
    /// when something it shows changed.
    pub fn showMango(self: *Bar, state: ?*const mango_state.MangoState) void {
        const monitor = findMonitor(state, self.output_name.slice()) orelse &mango_state.Monitor{};
        const tags = if (self.shows(.tags)) monitor.tags else @as([tags_module.slot_count]mango_state.Tag, @splat(.{}));
        const title = if (self.shows(.title)) monitor.title else mango_state.Title{};
        if (std.meta.eql(tags, self.tags) and std.meta.eql(title, self.title)) return;
        const was_active = tags_module.activeSlot(&self.tags);
        self.tags = tags;
        self.title = title;
        self.dirty = true;
        self.slideTagMark(was_active, monotonic.nowMs());
    }

    // Starts the active mark sliding from the tag that was active, from
    // where it is now when it is still on its way from an earlier switch.
    fn slideTagMark(self: *Bar, was_active: ?u8, now_ms: i64) void {
        const to = tags_module.activeSlot(&self.tags) orelse return;
        const from_slot = was_active orelse return;
        if (from_slot == to) return;
        const from = if (self.tag_slide) |slide| slide.valueAt(now_ms) else @as(f32, @floatFromInt(from_slot));
        self.tag_slide = self.animator.start("tag", from, @floatFromInt(to), durations.tag_slide_ms, easing.standard, now_ms);
    }

    /// Lights the popout trigger module under the pointer (null: none); the
    /// bar is drawn again on the next `redraw`.
    pub fn pointAt(self: *Bar, over: ?popout_kind.Kind) void {
        const item: ?u8 = if (over) |kind| @backingInt(kind) else null;
        if (self.hover.pointAt(&self.animator, "bar hover", item, monotonic.nowMs())) self.dirty = true;
    }

    /// How lit the module of `kind` is at `now_ms`, from 0 to 1.
    pub fn hoverOf(self: *const Bar, kind: popout_kind.Kind, now_ms: i64) f32 {
        return self.hover.of(@backingInt(kind), now_ms);
    }

    /// Where the sliding active mark is at `now_ms`, in tag slots; null
    /// when it rests on the active tag.
    pub fn tagSlideAt(self: *const Bar, now_ms: i64) ?f32 {
        const slide = self.tag_slide orelse return null;
        return slide.valueAt(now_ms);
    }

    /// Hands `change` to its module when this bar shows that module, and
    /// marks the bar for a repaint when the module says the change is visible.
    pub fn update(self: *Bar, change: bar_modules.Change) void {
        if (!self.shows(change.module())) return;
        const visible = switch (change) {
            .clock => |text| self.clock.take(text),
        };
        if (visible) self.dirty = true;
    }

    /// Takes the tray icons to draw (empty without a tray); marks the bar
    /// for a repaint when it shows the tray.
    pub fn showTray(self: *Bar, entries: []const TrayEntry) void {
        if (!self.shows(.tray)) return;
        self.tray_entries = entries;
        self.dirty = true;
    }

    /// Takes the battery reading; marks the bar for a repaint when it shows
    /// the battery and the reading changed.
    pub fn showBattery(self: *Bar, reading: battery_state.Reading) void {
        if (!self.shows(.battery)) return;
        // The estimates are kept for the popout but do not show on the bar.
        if (!reading.looksLike(self.battery)) self.dirty = true;
        self.battery = reading;
    }

    /// Takes the network reading; marks the bar for a repaint when it shows
    /// the network and the reading changed.
    pub fn showNetwork(self: *Bar, reading: network_state.Reading) void {
        if (!self.shows(.network)) return;
        if (std.meta.eql(reading, self.network)) return;
        self.network = reading;
        self.dirty = true;
    }

    /// Takes the bluetooth reading; marks the bar for a repaint when it shows
    /// bluetooth and the reading changed.
    pub fn showBluetooth(self: *Bar, reading: bluetooth_state.Reading) void {
        if (!self.shows(.bluetooth)) return;
        if (std.meta.eql(reading, self.bluetooth)) return;
        self.bluetooth = reading;
        self.dirty = true;
    }

    /// Takes the audio reading; marks the bar for a repaint when it shows
    /// audio and the reading changed.
    pub fn showAudio(self: *Bar, reading: audio_state.Reading) void {
        if (!self.shows(.audio)) return;
        if (std.meta.eql(reading, self.audio)) return;
        self.audio = reading;
        self.dirty = true;
    }

    /// Takes the music reading; marks the bar for a repaint when it shows
    /// music and the reading changed.
    pub fn showMusic(self: *Bar, reading: music_state.Reading) void {
        if (!self.shows(.music)) return;
        if (std.meta.eql(reading, self.music)) return;
        self.music = reading;
        self.dirty = true;
    }

    /// Returns the index of the tray icon under `x` (surface pixels), or
    /// null when the pointer is not over one.
    pub fn trayItemAt(self: *const Bar, x: f64) ?usize {
        const tray_x = self.tray_x orelse return null;
        return tray_module.hitTest(x - @as(f64, @floatFromInt(tray_x)), self.tray_entries.len);
    }

    /// Returns the popout trigger under `x` (surface pixels) and where it
    /// was drawn, or null when the pointer is not over one.
    pub fn popoutAt(self: *const Bar, x: f64) ?PopoutHit {
        for (std.enums.values(popout_kind.Kind)) |kind| {
            const span = self.popout_spans.get(kind) orelse continue;
            if (span.contains(x)) return .{ .kind = kind, .span = span };
        }
        return null;
    }

    /// True when `x` (surface pixels) is on the controls button.
    pub fn controlsAt(self: *const Bar, x: f64) bool {
        const span = self.controls_span orelse return false;
        return controls_module.hits(span.x, span.width, x);
    }

    /// Returns the tag number under `x` (surface pixels), or null when the
    /// pointer is not over a tag.
    pub fn tagAt(self: *const Bar, x: f64) ?u8 {
        const tags_x = self.tags_x orelse return null;
        return tags_module.hitTest(x - @as(f64, @floatFromInt(tags_x)));
    }

    /// Draws the bar if the compositor asked or something shown changed.
    pub fn redraw(self: *Bar) !void {
        if (self.isClosed()) return;
        if (!self.surface.needs_draw and !self.dirty and !self.surface.frameReady()) return;
        // Not configured yet: the first configure sets `needs_draw`.
        const size = self.surface.size() orelse return;

        // Both buffers busy: the release event wakes the loop and the flags
        // are still set, so the draw happens then.
        const buffer = try self.buffers.acquire(size.width, size.height) orelse return;
        const now = monotonic.nowMs();
        const moving = self.isMoving(now);
        try bar_painter.paint(self, buffer.canvas(), now);
        if (self.animator.frameDrawn(moving, now)) try self.surface.requestFrame();
        if (!moving) self.settle();
        try self.surface.present(buffer);
        self.dirty = false;
    }

    // True while the tag mark slides or a highlight fades.
    fn isMoving(self: *const Bar, now_ms: i64) bool {
        if (self.tag_slide) |slide| {
            if (!slide.done(now_ms)) return true;
        }
        return self.hover.moving(now_ms);
    }

    // Nothing moves any more, so the finished tweens go.
    fn settle(self: *Bar) void {
        self.tag_slide = null;
        self.hover.settle();
    }

    /// Returns whether one of the bar's areas holds `module`.
    pub fn shows(self: *const Bar, module: schema.BarModule) bool {
        for (&self.areas) |*area| {
            if (std.mem.indexOfScalar(schema.BarModule, area.slice(), module) != null) return true;
        }
        return false;
    }
};

// The monitor in `state` called `name`; null without Mango or a name.
fn findMonitor(state: ?*const mango_state.MangoState, name: []const u8) ?*const mango_state.Monitor {
    const known = state orelse return null;
    if (name.len == 0) return null;
    for (known.monitorSlice()) |*monitor| {
        if (std.mem.eql(u8, monitor.name.slice(), name)) return monitor;
    }
    return null;
}

// Sticks to the chosen edge and spans the whole width.
fn anchorsFor(position: schema.BarPosition) layer_surface.Anchors {
    return switch (position) {
        .top => .{ .top = true, .left = true, .right = true },
        .bottom => .{ .bottom = true, .left = true, .right = true },
    };
}

test "the bar sticks to the edge the config names" {
    try std.testing.expect(anchorsFor(.top).top and !anchorsFor(.top).bottom);
    try std.testing.expect(anchorsFor(.bottom).bottom and !anchorsFor(.bottom).top);
}

test "a bar finds its monitor by output name" {
    var state = mango_state.MangoState{};
    const line = "{\"monitors\":[{\"name\":\"DP-1\"},{\"name\":\"HEADLESS-1\",\"active_client\":{\"title\":\"hi\"}}]}";
    _ = try state.applyLine(std.testing.allocator, line);
    const found = findMonitor(&state, "HEADLESS-1").?;
    try std.testing.expectEqualStrings("hi", found.title.slice());
    try std.testing.expect(findMonitor(&state, "HDMI-A-1") == null);
    try std.testing.expect(findMonitor(&state, "") == null);
    try std.testing.expect(findMonitor(null, "DP-1") == null);
}

// A bar needs a compositor, so this only makes sure that the code compiles; the
// headless rig checks that it works.
test {
    std.testing.refAllDecls(Bar);
}
