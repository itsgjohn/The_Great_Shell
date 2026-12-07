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
const title_module = @import("modules/title.zig");
const tray_module = @import("modules/tray.zig");
const battery_module = @import("modules/battery.zig");
const network_module = @import("modules/network.zig");
const bluetooth_module = @import("modules/bluetooth.zig");
const audio_module = @import("modules/audio.zig");
const music_module = @import("modules/music.zig");
const bar_modules = @import("bar_modules.zig");
const controls_module = @import("modules/controls.zig");
const bar_painter = @import("bar_painter.zig");
const popout_kind = @import("../popout/popout_kind.zig");
const Animator = @import("../anim/animator.zig").Animator;
const HoverFade = @import("../anim/hover_fade.zig").HoverFade;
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
    tags: tags_module.Tags = .{},
    title: title_module.Title = .{},
    clock: clock_module.Clock = .{},
    tray: tray_module.Tray = .{},
    battery: battery_module.Battery = .{},
    network: network_module.Network = .{},
    bluetooth: bluetooth_module.Bluetooth = .{},
    audio: audio_module.Audio = .{},
    music: music_module.Music = .{},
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

    // Takes the tags and title of this bar's monitor from `state` (null: no
    // Mango, so empty tags and no title). True when either one changed.
    fn takeMango(self: *Bar, state: ?*const mango_state.MangoState) bool {
        const monitor = findMonitor(state, self.output_name.slice()) orelse &mango_state.Monitor{};
        const tags = if (self.shows(.tags)) monitor.tags else @as([tags_module.slot_count]mango_state.Tag, @splat(.{}));
        const title = if (self.shows(.title)) monitor.title else mango_state.Title{};
        const tags_changed = self.tags.take(tags, &self.animator, monotonic.nowMs());
        const title_changed = self.title.take(title);
        return tags_changed or title_changed;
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

    /// Hands `change` to its modules when this bar shows one of them, and
    /// marks the bar for a repaint when a module says the change is visible.
    pub fn update(self: *Bar, change: bar_modules.Change) void {
        if (!self.showsAny(change.modules())) return;
        const visible = switch (change) {
            .clock => |text| self.clock.take(text),
            .mango => |state| self.takeMango(state),
            .tray => |entries| self.tray.take(entries),
            .battery => |reading| self.battery.take(reading),
            .network => |reading| self.network.take(reading),
            .bluetooth => |reading| self.bluetooth.take(reading),
            .audio => |reading| self.audio.take(reading),
            .music => |reading| self.music.take(reading),
        };
        if (visible) self.dirty = true;
    }

    /// Returns the index of the tray icon under `x` (surface pixels), or
    /// null when the pointer is not over one.
    pub fn trayItemAt(self: *const Bar, x: f64) ?usize {
        const tray_x = self.tray_x orelse return null;
        return tray_module.hitTest(x - @as(f64, @floatFromInt(tray_x)), self.tray.entries.len);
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
        return self.tags.moving(now_ms) or self.hover.moving(now_ms);
    }

    // Nothing moves any more, so the finished tweens go.
    fn settle(self: *Bar) void {
        self.tags.settle();
        self.hover.settle();
    }

    // True when the bar shows at least one of `modules`.
    fn showsAny(self: *const Bar, modules: []const schema.BarModule) bool {
        for (modules) |module| {
            if (self.shows(module)) return true;
        }
        return false;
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
