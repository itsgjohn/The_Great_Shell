// SPDX-License-Identifier: GPL-3.0-or-later
//! The on-screen display on screen: one small overlay card with an icon, a
//! value bar and the percent. The surface is made when a value is shown and
//! destroyed when it is hidden, so while hidden nothing is held. It has an
//! empty input region, so clicks pass through to the windows below. With
//! animation on it fades in when it appears.

const std = @import("std");
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Connection = @import("../wayland/connection.zig").Connection;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const Screen = @import("../overlays/overlay_screen.zig").Screen;
const layer_surface = @import("../wayland/layer_surface.zig");
const LayerSurface = layer_surface.LayerSurface;
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const card_widget = @import("../popout/widgets/card.zig");
const slider = @import("../popout/widgets/slider.zig");
const Animator = @import("../anim/animator.zig").Animator;
const Tween = @import("../anim/tween.zig").Tween;
const easing = @import("../anim/easing.zig");
const durations = @import("../anim/durations.zig");
const monotonic = @import("../anim/monotonic.zig");
const popup_motion = @import("../notifications/popup_motion.zig");
const audio_state = @import("../audio/audio_state.zig");
const osd_model = @import("osd_model.zig");

const Display = osd_model.Display;

/// What the panel shows: a value and where on screen.
pub const View = struct {
    display: Display,
    position: schema.OsdPosition,
};
const log = std.log.scoped(.osd);

/// Compositor rules can match the panel by this name.
const namespace = "ryoku-osd";
/// Size of the card in pixels.
pub const width = 280;
pub const height = 56;
/// Space between the card and the screen edge it sits against.
pub const edge_margin = 48;
/// The panel appears on the first output.
const output_index = 0;
/// Room for the icon, and the gap after it and before the percent.
const icon_slot = 28;
const part_gap = 8;
/// Room for "100%".
const percent_slot = 48;
/// Brightness icon steps: below `low_percent` the low icon, below
/// `medium_percent` the medium one, else the high one.
const low_percent = 34;
const medium_percent = 67;
/// Largest text a percent needs, "100%".
const percent_text_len = 4;

/// The surface while the panel is shown.
const OpenSurface = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
};

/// The panel. Make with `.{}`; free with `deinit` before closing the
/// connection.
pub const Panel = struct {
    /// Draws no icons from the overlay set's own icon font.
    pub const uses_own_icon_font = false;
    /// Never takes the keyboard.
    pub const takes_keyboard = false;

    allocator: std.mem.Allocator = undefined,
    open: ?OpenSurface = null,
    position: schema.OsdPosition = .bottom,
    /// What is shown; null while hidden.
    display: ?Display = null,
    /// How far it has appeared; null once in place (always with animation off).
    appear: ?Tween = null,
    animator: Animator = .{ .settings = .{}, .surface_name = "osd" },
    /// Set when what is shown changed; cleared once it is on screen.
    dirty: bool = false,
    /// Animation frames of surfaces already closed, for the exit log.
    closed_frames: u64 = 0,

    /// Removes the panel.
    pub fn deinit(self: *Panel) void {
        self.closeSurface();
    }

    /// Shows `view`, or hides the panel when it is null. The surface is
    /// made on the first show. A failure is logged; the panel then stays off
    /// until the next change.
    pub fn show(self: *Panel, screen: Screen, view: ?View) void {
        self.allocator = screen.allocator;
        self.animator.settings = screen.animation;
        const wanted = view orelse return self.hide();
        if (wanted.position != self.position) self.closeSurface();
        self.position = wanted.position;
        if (self.display == null or !std.meta.eql(self.display.?, wanted.display)) self.dirty = true;
        self.display = wanted.display;
        self.openSurface(screen.connection) catch |err| {
            log.warn("osd: cannot open the panel: {s}", .{@errorName(err)});
        };
    }

    /// True when `surface` is the panel's.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        const open = self.open orelse return false;
        return open.surface.id() == surface;
    }

    fn hide(self: *Panel) void {
        self.display = null;
        self.closeSurface();
    }

    fn openSurface(self: *Panel, connection: *const Connection) !void {
        if (self.open != null or connection.outputCount() == 0) return;
        const surface = try LayerSurface.create(self.allocator, connection, output_index, .{
            .namespace = namespace,
            .width = width,
            .height = height,
            .exclusive_zone = 0,
            .anchors = anchorsFor(self.position),
            .margins = marginsFor(self.position),
            .layer = .overlay,
            .click_through = true,
        });
        self.open = .{ .surface = surface, .buffers = BufferPair.init(self.allocator, connection, .translucent) };
        self.appear = self.animator.start("osd in", 0, 1, durations.osd_in_ms, easing.standard, monotonic.nowMs());
        self.dirty = true;
    }

    fn closeSurface(self: *Panel) void {
        var open = self.open orelse return;
        // The surface goes first, so the buffers are no longer shown when freed.
        open.surface.destroy();
        open.buffers.deinit();
        self.open = null;
        self.appear = null;
        self.closed_frames += self.animator.frames;
        self.animator.frames = 0;
    }

    /// Animation frames drawn so far, for the exit log.
    pub fn frameCount(self: *const Panel) u64 {
        return self.closed_frames + self.animator.frames;
    }

    /// Repaints on the next `update`, for a new palette.
    pub fn markDirty(self: *Panel) void {
        self.dirty = true;
    }

    /// Draws the panel when the compositor asked, the value changed or an
    /// animation frame is due.
    pub fn update(self: *Panel, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        const open = if (self.open) |*surface| surface else return;
        if (open.surface.closed) return self.hide();
        if (!open.surface.needs_draw and !self.dirty and !open.surface.frameReady()) return;
        const display = self.display orelse return;
        const size = open.surface.size() orelse return;
        const buffer = try open.buffers.acquire(size.width, size.height) orelse return;
        const canvas = buffer.canvas();
        const kit = paint_kit.Kit{ .font = font, .icons = icons, .big_icons = null, .palette = palette };
        try drawCard(kit, canvas, display);
        const now = monotonic.nowMs();
        const moving = if (self.appear) |tween| !tween.done(now) else false;
        if (self.appear) |tween| popup_motion.fade(canvas.pixels, tween.valueAt(now));
        if (self.animator.frameDrawn(moving, now)) try open.surface.requestFrame();
        if (!moving) self.appear = null;
        try open.surface.present(buffer);
        self.dirty = false;
    }
};

// Background, icon, bar and percent, then the cut corners.
fn drawCard(kit: paint_kit.Kit, canvas: Canvas, display: Display) !void {
    card_widget.drawBackground(canvas, kit.palette);
    const row_top: i32 = (height - slider.height) / 2;
    const icon_colour = kit.palette.primary;
    _ = try paint_kit.Kit.drawIcon(canvas, kit.icons, paint_kit.card_padding, 0, height, iconName(display), icon_colour);
    const bar_left = paint_kit.card_padding + icon_slot + part_gap;
    const bar_width: u32 = width - bar_left - part_gap - percent_slot - paint_kit.card_padding;
    slider.draw(canvas, kit.palette, bar_left, row_top, bar_width, display.percent);
    var text: [percent_text_len]u8 = undefined;
    const label = std.fmt.bufPrint(&text, "{d}%", .{display.percent}) catch return;
    try kit.drawTextRight(canvas, width - paint_kit.card_padding, 0, height, label, kit.palette.on_surface);
    card_widget.finish(canvas);
}

/// The icon name that shows `display`; volume follows the bar's audio icon.
pub fn iconName(display: Display) []const u8 {
    switch (display.kind) {
        .volume => {
            const reading = audio_state.Reading{ .available = true, .percent = display.percent, .muted = display.muted };
            return reading.iconName();
        },
        .brightness => {
            if (display.percent < low_percent) return "brightness_low";
            if (display.percent < medium_percent) return "brightness_medium";
            return "brightness_high";
        },
    }
}

fn anchorsFor(position: schema.OsdPosition) layer_surface.Anchors {
    return switch (position) {
        .bottom => .{ .bottom = true },
        .top => .{ .top = true },
        .center => .{},
    };
}

fn marginsFor(position: schema.OsdPosition) layer_surface.Margins {
    return switch (position) {
        .bottom => .{ .bottom = edge_margin },
        .top => .{ .top = edge_margin },
        .center => .{},
    };
}

test "volume icons follow the bar's audio icon, muted wins" {
    try std.testing.expectEqualStrings("volume_up", iconName(.{ .kind = .volume, .percent = 80 }));
    try std.testing.expectEqualStrings("volume_off", iconName(.{ .kind = .volume, .percent = 80, .muted = true }));
}

test "brightness icons step with the level" {
    try std.testing.expectEqualStrings("brightness_low", iconName(.{ .kind = .brightness, .percent = 10 }));
    try std.testing.expectEqualStrings("brightness_medium", iconName(.{ .kind = .brightness, .percent = 50 }));
    try std.testing.expectEqualStrings("brightness_high", iconName(.{ .kind = .brightness, .percent = 90 }));
}

test "the panel sits against its edge and centres in the middle" {
    try std.testing.expect(anchorsFor(.bottom).bottom);
    try std.testing.expectEqual(@as(i32, edge_margin), marginsFor(.top).top);
    try std.testing.expectEqual(@as(i32, 0), marginsFor(.center).bottom);
}

// Creating a surface needs a compositor; the headless check covers it.
test {
    std.testing.refAllDecls(Panel);
}
