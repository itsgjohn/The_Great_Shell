// SPDX-License-Identifier: GPL-3.0-or-later
//! The control centre on screen: a panel surface anchored to one edge of the
//! first output (full height, clear of the bar's zone) that takes the
//! keyboard, and behind it a see-through surface over the whole output that
//! catches clicks away from the panel. Both are made on show and destroyed
//! on hide, so a closed panel holds nothing. With animation on the panel
//! slides in from its edge.

const std = @import("std");
const Screen = @import("../overlays/overlay_screen.zig").Screen;
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Connection = @import("../wayland/connection.zig").Connection;
const LayerSurface = @import("../wayland/layer_surface.zig").LayerSurface;
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const Keyboard = @import("../wayland/keyboard.zig").Keyboard;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const pointer_gesture = @import("../overlays/pointer_gesture.zig");
const ControlsInput = @import("control_centre.zig").PointerInput;
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const card = @import("../popout/widgets/card.zig");
const Animator = @import("../anim/animator.zig").Animator;
const Tween = @import("../anim/tween.zig").Tween;
const easing = @import("../anim/easing.zig");
const durations = @import("../anim/durations.zig");
const monotonic = @import("../anim/monotonic.zig");
const popup_motion = @import("../notifications/popup_motion.zig");
const section_content = @import("sections/section_content.zig");

const View = section_content.View;
const Hit = section_content.Hit;

/// Compositor rules can match the panel and its backdrop by these names.
const panel_namespace = "ryoku-controls";
const backdrop_namespace = "ryoku-controls-backdrop";
/// The panel appears on the first output.
const output_index = 0;
/// The backdrop covers the whole output, bar included.
const cover_everything_zone = -1;
/// The panel keeps clear of the bar's zone.
const respect_other_zones = 0;
/// Space between the panel and the screen edges.
const edge_gap = 8;
/// A fully see-through pixel, for the backdrop.
const clear_pixel: u32 = 0;

/// The surfaces and keyboard while the panel is shown.
const OpenSurfaces = struct {
    backdrop: *LayerSurface,
    backdrop_buffers: BufferPair,
    panel: *LayerSurface,
    panel_buffers: BufferPair,
    /// Null when the keyboard could not be opened; the pointer still works.
    keyboard: ?*Keyboard,
    /// What the panel was made for; a change makes it anew.
    width: u32,
    edge: schema.ControlsEdge,
};

/// The control centre's surfaces. Make with `.{}`; free with `deinit`
/// before closing the connection.
pub const Panel = struct {
    /// Draws icons from the overlay set's own icon font when the bars have
    /// none, so the set keeps that font open while this panel is shown.
    pub const uses_own_icon_font = true;
    /// Takes the keyboard while shown: a keyboard overlay.
    pub const takes_keyboard = true;

    allocator: std.mem.Allocator = undefined,
    open: ?OpenSurfaces = null,
    /// What is shown; null while hidden.
    view: ?View = null,
    /// How far it has slid in; null once in place (always with animation off).
    appear: ?Tween = null,
    animator: Animator = .{ .settings = .{}, .surface_name = "controls" },
    /// Set when what is shown changed; cleared once it is on screen.
    dirty: bool = false,
    /// Animation frames of surfaces already closed, for the exit log.
    closed_frames: u64 = 0,
    /// Set when the compositor destroyed a surface; see `takeCompositorClosed`.
    compositor_closed: bool = false,

    /// Removes the panel from the screen.
    pub fn deinit(self: *Panel) void {
        self.closeSurfaces();
    }

    /// Shows `view`, or hides the panel when it is null. The surfaces and
    /// keyboard are made on the first show. A failure is logged; the panel
    /// then stays off screen until the next change.
    pub fn show(self: *Panel, screen: Screen, view: ?View) void {
        self.allocator = screen.allocator;
        self.animator.settings = screen.animation;
        self.view = view;
        const shown = view orelse return self.closeSurfaces();
        self.dirty = true;
        if (self.open) |open| {
            if (open.width == shown.width and open.edge == shown.edge) return;
            self.closeSurfaces();
        }
        self.openSurfaces(screen, shown) catch |err| {
            std.log.warn("controls: cannot open the panel: {s}", .{@errorName(err)});
        };
    }

    fn openSurfaces(self: *Panel, screen: Screen, view: View) !void {
        const connection = screen.connection;
        if (connection.outputCount() == 0) return;
        // The backdrop is made first, so the panel lies above it.
        const backdrop = try LayerSurface.create(self.allocator, connection, output_index, .{
            .namespace = backdrop_namespace,
            .height = 0,
            .exclusive_zone = cover_everything_zone,
            .anchors = .{ .top = true, .bottom = true, .left = true, .right = true },
            .layer = .overlay,
        });
        errdefer backdrop.destroy();
        const on_right = view.edge == .right;
        const panel = try LayerSurface.create(self.allocator, connection, output_index, .{
            .namespace = panel_namespace,
            .width = view.width,
            .height = 0,
            .exclusive_zone = respect_other_zones,
            .anchors = .{ .top = true, .bottom = true, .left = !on_right, .right = on_right },
            .margins = .{ .top = edge_gap, .bottom = edge_gap, .left = edge_gap, .right = edge_gap },
            .layer = .overlay,
            .keyboard = .exclusive,
        });
        const keyboard = Keyboard.create(self.allocator, connection, screen.key_repeat) catch |err| blk: {
            std.log.warn("controls: no keyboard: {s}", .{@errorName(err)});
            break :blk null;
        };
        self.open = .{
            .backdrop = backdrop,
            .backdrop_buffers = BufferPair.init(self.allocator, connection, .translucent),
            .panel = panel,
            .panel_buffers = BufferPair.init(self.allocator, connection, .translucent),
            .keyboard = keyboard,
            .width = view.width,
            .edge = view.edge,
        };
        self.appear = self.animator.start("controls in", 0, 1, durations.controls_in_ms, easing.standard, monotonic.nowMs());
    }

    fn closeSurfaces(self: *Panel) void {
        var open = self.open orelse return;
        if (open.keyboard) |keyboard| keyboard.destroy();
        // Surfaces go first, so their buffers are no longer shown when freed.
        open.panel.destroy();
        open.backdrop.destroy();
        open.panel_buffers.deinit();
        open.backdrop_buffers.deinit();
        self.open = null;
        self.appear = null;
        self.closed_frames += self.animator.frames;
        self.animator.frames = 0;
    }

    /// True once after the compositor closed a surface, so the owner of the
    /// panel's state can mark it closed too.
    pub fn takeCompositorClosed(self: *Panel) bool {
        const was_closed = self.compositor_closed;
        self.compositor_closed = false;
        return was_closed;
    }

    /// Animation frames drawn so far, for the exit log.
    pub fn frameCount(self: *const Panel) u64 {
        return self.closed_frames + self.animator.frames;
    }

    /// Repaints on the next `update`, for a new palette.
    pub fn markDirty(self: *Panel) void {
        self.dirty = true;
    }

    /// The panel surface's id while shown, for the pointer.
    pub fn surfaceId(self: *const Panel) ?SurfaceId {
        const open = self.open orelse return null;
        return open.panel.id();
    }

    /// The backdrop surface's id while shown.
    pub fn backdropId(self: *const Panel) ?SurfaceId {
        const open = self.open orelse return null;
        return open.backdrop.id();
    }

    /// True when `surface` is the panel's or its backdrop's.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        const open = self.open orelse return false;
        return open.panel.id() == surface or open.backdrop.id() == surface;
    }

    /// What the pointer did on the control centre or its backdrop, as its input; null when
    /// the pointer is elsewhere or the gesture means nothing here.
    pub fn pointerInput(self: *const Panel, at: pointer_gesture.PointerAt, gesture: pointer_gesture.Gesture) ?ControlsInput {
        if (!self.isSurface(at.surface)) return null;
        return pointer_gesture.hoverOrPress(ControlsInput, self.hitAt(at.surface, at.x, at.y), gesture);
    }

    /// What the pointer at `x`, `y` on `surface` is over: the backdrop is
    /// always outside the panel.
    pub fn hitAt(self: *const Panel, surface: SurfaceId, x: f64, y: f64) Hit {
        const open = self.open orelse return .outside;
        if (open.panel.id() != surface) return .outside;
        const view = self.view orelse return .outside;
        const size = open.panel.size() orelse return .outside;
        const layout = section_content.layoutFor(&view, size.width, size.height);
        return section_content.hitAt(&layout, &view, x, y);
    }

    /// What the control centre needs with each key: the panel's height
    /// once the compositor gave it, else null.
    pub fn keyContext(self: *const Panel) ?u32 {
        const open = self.open orelse return null;
        const size = open.panel.size() orelse return null;
        return size.height;
    }

    /// The keyboard while shown, for the overlay set's key drain and
    /// repeat timer; null while hidden or when it could not be opened.
    pub fn keyboardInUse(self: *const Panel) ?*Keyboard {
        const open = self.open orelse return null;
        return open.keyboard;
    }

    /// Draws the backdrop and the panel when the compositor asked, what is
    /// shown changed or an animation frame is due.
    pub fn update(self: *Panel, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        const open = if (self.open) |*surfaces| surfaces else return;
        if (open.panel.closed or open.backdrop.closed) {
            self.closeSurfaces();
            self.compositor_closed = true;
            return;
        }
        try drawBackdrop(open);
        if (!open.panel.needs_draw and !self.dirty and !open.panel.frameReady()) return;
        const view = self.view orelse return;
        const size = open.panel.size() orelse return;
        const buffer = try open.panel_buffers.acquire(size.width, size.height) orelse return;
        const canvas = buffer.canvas();
        const kit = paint_kit.Kit{ .font = font, .icons = icons, .big_icons = null, .palette = palette };
        card.drawBackground(canvas, palette);
        const layout = section_content.layoutFor(&view, size.width, size.height);
        for (layout.slice()) |placed| try section_content.draw(kit, canvas, placed, &view);
        card.finish(canvas);
        const now = monotonic.nowMs();
        const moving = if (self.appear) |tween| !tween.done(now) else false;
        if (self.appear) |tween| popup_motion.apply(canvas, tween.valueAt(now), motionEdge(view.edge));
        if (self.animator.frameDrawn(moving, now)) try open.panel.requestFrame();
        if (!moving) self.appear = null;
        try open.panel.present(buffer);
        self.dirty = false;
    }
};

// The backdrop is drawn once per configure: it never changes, it only has
// to exist to catch the clicks.
fn drawBackdrop(open: *OpenSurfaces) !void {
    if (!open.backdrop.needs_draw) return;
    const size = open.backdrop.size() orelse return;
    const buffer = try open.backdrop_buffers.acquire(size.width, size.height) orelse return;
    @memset(buffer.canvas().pixels, clear_pixel);
    try open.backdrop.present(buffer);
}

fn motionEdge(edge: schema.ControlsEdge) popup_motion.Edge {
    return switch (edge) {
        .right => .right,
        .left => .left,
    };
}

test "the panel slides in from its own edge" {
    try std.testing.expectEqual(popup_motion.Edge.right, motionEdge(.right));
    try std.testing.expectEqual(popup_motion.Edge.left, motionEdge(.left));
}

// Creating surfaces needs a compositor; the headless check covers them.
test {
    std.testing.refAllDecls(Panel);
}
