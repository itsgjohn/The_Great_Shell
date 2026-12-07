// SPDX-License-Identifier: GPL-3.0-or-later
//! The launcher on screen: one overlay layer surface covering the first
//! output (a dimmed backdrop with the panel in it) that takes the keyboard
//! while it is shown. The surface and the keyboard are made on show and
//! destroyed on hide, so a closed launcher holds neither. A click on the
//! backdrop closes the launcher: covering the output is what lets the shell
//! see that click. With animation on it fades in.

const std = @import("std");
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Connection = @import("../wayland/connection.zig").Connection;
const LayerSurface = @import("../wayland/layer_surface.zig").LayerSurface;
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const keyboard_module = @import("../wayland/keyboard.zig");
const Keyboard = keyboard_module.Keyboard;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const Animator = @import("../anim/animator.zig").Animator;
const Tween = @import("../anim/tween.zig").Tween;
const easing = @import("../anim/easing.zig");
const durations = @import("../anim/durations.zig");
const monotonic = @import("../anim/monotonic.zig");
const popup_motion = @import("../notifications/popup_motion.zig");
const launcher_layout = @import("launcher_layout.zig");
const launcher_painter = @import("launcher_painter.zig");

const View = launcher_painter.View;
const Layout = launcher_layout.Layout;

/// Compositor rules can match the launcher by this name.
const namespace = "ryoku-launcher";
/// The launcher appears on the first output.
const output_index = 0;
/// Covers the whole output, bar included, instead of keeping clear of it.
const cover_everything_zone = -1;

/// The surface and keyboard while the launcher is shown.
const OpenSurface = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
    /// Null when the keyboard could not be opened; the pointer still works.
    keyboard: ?*Keyboard,
};

/// The launcher's surface. Make with `.{}`; free with `deinit` before
/// closing the connection.
pub const Panel = struct {
    /// Draws icons from the overlay set's own icon font when the bars have
    /// none, so the set keeps that font open while this panel is shown.
    pub const uses_own_icon_font = true;

    allocator: std.mem.Allocator = undefined,
    open: ?OpenSurface = null,
    /// What is shown; null while hidden.
    view: ?View = null,
    /// How far it has faded in; null once in place (always with animation off).
    appear: ?Tween = null,
    animator: Animator = .{ .settings = .{}, .surface_name = "launcher" },
    /// Set when what is shown changed; cleared once it is on screen.
    dirty: bool = false,
    /// Animation frames of surfaces already closed, for the exit log.
    closed_frames: u64 = 0,
    /// Set when the compositor destroyed the surface; see `takeCompositorClosed`.
    compositor_closed: bool = false,

    /// Removes the launcher from the screen.
    pub fn deinit(self: *Panel) void {
        self.closeSurface();
    }

    /// Shows `view`, or hides the launcher when it is null. The surface and
    /// keyboard are made on the first show. A failure is logged; the
    /// launcher then stays off screen until the next change.
    pub fn show(
        self: *Panel,
        allocator: std.mem.Allocator,
        connection: *const Connection,
        view: ?View,
        animation: schema.Animation,
    ) void {
        self.allocator = allocator;
        self.animator.settings = animation;
        self.view = view;
        if (view == null) return self.closeSurface();
        self.dirty = true;
        self.openSurface(connection) catch |err| {
            std.log.warn("launcher: cannot open the panel: {s}", .{@errorName(err)});
        };
    }

    fn openSurface(self: *Panel, connection: *const Connection) !void {
        if (self.open != null or connection.outputCount() == 0) return;
        const surface = try LayerSurface.create(self.allocator, connection, output_index, .{
            .namespace = namespace,
            .width = 0,
            .height = 0,
            .exclusive_zone = cover_everything_zone,
            .anchors = .{ .top = true, .bottom = true, .left = true, .right = true },
            .layer = .overlay,
            .keyboard = .exclusive,
        });
        const keyboard = Keyboard.create(self.allocator, connection) catch |err| blk: {
            std.log.warn("launcher: no keyboard: {s}", .{@errorName(err)});
            break :blk null;
        };
        self.open = .{
            .surface = surface,
            .buffers = BufferPair.init(self.allocator, connection, .translucent),
            .keyboard = keyboard,
        };
        self.appear = self.animator.start("launcher in", 0, 1, durations.launcher_in_ms, easing.standard, monotonic.nowMs());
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
    /// the launcher's state can mark it closed too.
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

    /// True when `surface` is the launcher's.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        const own = self.surfaceId() orelse return false;
        return own == surface;
    }

    /// What the pointer at `x`, `y` on the surface is over; `outside` before
    /// the surface has a size.
    pub fn hitAt(self: *const Panel, x: f64, y: f64) launcher_layout.Hit {
        const layout = self.currentLayout() orelse return .outside;
        return layout.hitAt(x, y);
    }

    fn currentLayout(self: *const Panel) ?Layout {
        const open = self.open orelse return null;
        const view = self.view orelse return null;
        const size = open.surface.size() orelse return null;
        return Layout.compute(size.width, size.height, view.panel_width, view.rows.len, view.selected);
    }

    /// The oldest key event not yet handled, or null.
    pub fn nextKey(self: *Panel) ?keyboard_module.KeyEvent {
        const open = self.open orelse return null;
        const keyboard = open.keyboard orelse return null;
        return keyboard.nextEvent();
    }

    /// The key repeat timer to poll while shown, or null.
    pub fn repeatFd(self: *const Panel) ?std.posix.fd_t {
        const open = self.open orelse return null;
        const keyboard = open.keyboard orelse return null;
        return keyboard.repeatFd();
    }

    /// Queues the key repeats that are due; call when `repeatFd` is ready.
    pub fn handleRepeatTimer(self: *Panel) void {
        const open = self.open orelse return;
        const keyboard = open.keyboard orelse return;
        keyboard.handleRepeatTimer();
    }

    /// Draws the launcher when the compositor asked, what it shows changed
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
        try launcher_painter.draw(kit, canvas, layout, view);
        const now = monotonic.nowMs();
        const moving = if (self.appear) |tween| !tween.done(now) else false;
        if (self.appear) |tween| popup_motion.fade(canvas.pixels, tween.valueAt(now));
        if (self.animator.frameDrawn(moving, now)) try open.surface.requestFrame();
        if (!moving) self.appear = null;
        try open.surface.present(buffer);
        self.dirty = false;
    }
};

// Creating a surface needs a compositor; the headless check covers it.
test {
    std.testing.refAllDecls(Panel);
}
