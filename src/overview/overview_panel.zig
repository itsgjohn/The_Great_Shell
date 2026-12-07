// SPDX-License-Identifier: GPL-3.0-or-later
//! The overview on screen: one overlay layer surface covering the focused
//! monitor's output (a dimmed backdrop with the grid in it) that takes the
//! keyboard while it is shown. The surface and the keyboard are made on show
//! and destroyed on hide, so a closed overview holds neither. A click on the
//! backdrop closes it: covering the output is what lets the shell see that
//! click. With animation on it fades in. Shaped like the power menu's panel.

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
const OverviewInput = @import("overview_model.zig").PointerInput;
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const Animator = @import("../anim/animator.zig").Animator;
const Tween = @import("../anim/tween.zig").Tween;
const easing = @import("../anim/easing.zig");
const durations = @import("../anim/durations.zig");
const monotonic = @import("../anim/monotonic.zig");
const popup_motion = @import("../notifications/popup_motion.zig");
const overview_layout = @import("overview_layout.zig");
const overview_painter = @import("overview_painter.zig");

const View = overview_painter.View;

/// What the overview shows and the output it shows it on.
pub const OnMonitor = struct {
    view: View,
    /// The output's name; only read while the surface is made.
    monitor: []const u8,
};
const Layout = overview_layout.Layout;

/// Compositor rules can match the overview by this name.
const namespace = "ryoku-overview";
/// Used when no output has the focused monitor's name.
const fallback_output_index = 0;
/// Covers the whole output, bar included, instead of keeping clear of it.
const cover_everything_zone = -1;

/// The surface and keyboard while the overview is shown.
const OpenSurface = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
    /// Null when the keyboard could not be opened; the pointer still works.
    keyboard: ?*Keyboard,
};

/// The overview's surface. Make with `.{}`; free with `deinit` before
/// closing the connection.
pub const Panel = struct {
    /// Draws no icons from the overlay set's own icon font.
    pub const uses_own_icon_font = false;
    /// Takes the keyboard while shown: a keyboard overlay.
    pub const takes_keyboard = true;

    allocator: std.mem.Allocator = undefined,
    open: ?OpenSurface = null,
    /// What is shown; null while hidden.
    view: ?View = null,
    /// How far it has faded in; null once in place (always with animation off).
    appear: ?Tween = null,
    animator: Animator = .{ .settings = .{}, .surface_name = "overview" },
    /// Set when what is shown changed; cleared once it is on screen.
    dirty: bool = false,
    /// Animation frames of surfaces already closed, for the exit log.
    closed_frames: u64 = 0,
    /// Set when the compositor destroyed the surface; see `takeCompositorClosed`.
    compositor_closed: bool = false,

    /// Removes the overview from the screen.
    pub fn deinit(self: *Panel) void {
        self.closeSurface();
    }

    /// Shows `placed`, or hides the overview when it is null. The surface and
    /// keyboard are made on the first show, on the output its `monitor` names
    /// (the first one when none has that name). A failure is logged; the
    /// overview then stays off screen until the next change.
    pub fn show(self: *Panel, screen: Screen, placed: ?OnMonitor) void {
        self.allocator = screen.allocator;
        self.animator.settings = screen.animation;
        const wanted = placed orelse {
            self.view = null;
            return self.closeSurface();
        };
        self.view = wanted.view;
        self.dirty = true;
        self.openSurface(screen, wanted.monitor) catch |err| {
            std.log.warn("overview: cannot open the panel: {s}", .{@errorName(err)});
        };
    }

    fn openSurface(self: *Panel, screen: Screen, monitor: []const u8) !void {
        const connection = screen.connection;
        if (self.open != null or connection.outputCount() == 0) return;
        const surface = try LayerSurface.create(self.allocator, connection, outputIndexOf(connection, monitor), .{
            .namespace = namespace,
            .width = 0,
            .height = 0,
            .exclusive_zone = cover_everything_zone,
            .anchors = .{ .top = true, .bottom = true, .left = true, .right = true },
            .layer = .overlay,
            .keyboard = .exclusive,
        });
        const keyboard = Keyboard.create(self.allocator, connection, screen.key_repeat) catch |err| blk: {
            std.log.warn("overview: no keyboard: {s}", .{@errorName(err)});
            break :blk null;
        };
        self.open = .{
            .surface = surface,
            .buffers = BufferPair.init(self.allocator, connection, .translucent),
            .keyboard = keyboard,
        };
        self.appear = self.animator.start("overview in", 0, 1, durations.overview_in_ms, easing.standard, monotonic.nowMs());
    }

    fn closeSurface(self: *Panel) void {
        var open = self.open orelse return;
        if (open.keyboard) |keyboard| keyboard.destroy();
        // The surface goes first, so the buffers are no longer shown when freed.
        open.surface.destroy();
        open.buffers.deinit();
        self.open = null;
        self.appear = null;
        self.closed_frames += self.animator.frames;
        self.animator.frames = 0;
    }

    /// True once after the compositor closed the surface, so the owner of
    /// the overview's state can mark it closed too.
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

    /// The surface's id while shown, for the pointer.
    pub fn surfaceId(self: *const Panel) ?SurfaceId {
        const open = self.open orelse return null;
        return open.surface.id();
    }

    /// True when `surface` is the overview's.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        const own = self.surfaceId() orelse return false;
        return own == surface;
    }

    /// What the pointer did on the overview, as its input; null when
    /// the pointer is elsewhere or the gesture means nothing here.
    pub fn pointerInput(self: *const Panel, at: pointer_gesture.PointerAt, gesture: pointer_gesture.Gesture) ?OverviewInput {
        if (!self.isSurface(at.surface)) return null;
        return pointer_gesture.hoverOrPress(OverviewInput, self.hitAt(at.x, at.y), gesture);
    }

    /// What the pointer at `x`, `y` on the surface is over; `outside` before
    /// the surface has a size.
    pub fn hitAt(self: *const Panel, x: f64, y: f64) overview_layout.Hit {
        const layout = self.currentLayout() orelse return .outside;
        const view = self.view orelse return .outside;
        return layout.hitAt(view.contents, x, y);
    }

    fn currentLayout(self: *const Panel) ?Layout {
        const open = self.open orelse return null;
        const view = self.view orelse return null;
        const size = open.surface.size() orelse return null;
        return Layout.compute(size.width, size.height, view.columns, view.contents.area);
    }

    /// The keyboard while shown, for the overlay set's key drain and
    /// repeat timer; null while hidden or when it could not be opened.
    pub fn keyboardInUse(self: *const Panel) ?*Keyboard {
        const open = self.open orelse return null;
        return open.keyboard;
    }

    /// Draws the overview when the compositor asked, what it shows changed
    /// or an animation frame is due.
    pub fn update(self: *Panel, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        const open = if (self.open) |*surface| surface else return;
        if (open.surface.closed) {
            self.closeSurface();
            self.compositor_closed = true;
            return;
        }
        if (!open.surface.needs_draw and !self.dirty and !open.surface.frameReady()) return;
        const view = self.view orelse return;
        const layout = self.currentLayout() orelse return;
        const size = open.surface.size() orelse return;
        const buffer = try open.buffers.acquire(size.width, size.height) orelse return;
        const canvas = buffer.canvas();
        const kit = paint_kit.Kit{ .font = font, .icons = icons, .big_icons = null, .palette = palette };
        try overview_painter.draw(kit, canvas, layout, view);
        const now = monotonic.nowMs();
        const moving = if (self.appear) |tween| !tween.done(now) else false;
        if (self.appear) |tween| popup_motion.fade(canvas.pixels, tween.valueAt(now));
        if (self.animator.frameDrawn(moving, now)) try open.surface.requestFrame();
        if (!moving) self.appear = null;
        try open.surface.present(buffer);
        self.dirty = false;
    }
};

// The output whose name is `monitor`, so the overview opens where the user
// is looking.
fn outputIndexOf(connection: *const Connection, monitor: []const u8) usize {
    for (0..connection.outputCount()) |index| {
        const name = connection.outputName(index) orelse continue;
        if (std.mem.eql(u8, name, monitor)) return index;
    }
    return fallback_output_index;
}

// Creating a surface needs a compositor; the headless check covers it.
test {
    std.testing.refAllDecls(Panel);
}
