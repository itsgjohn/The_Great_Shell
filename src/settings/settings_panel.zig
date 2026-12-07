// SPDX-License-Identifier: GPL-3.0-or-later
//! The settings window on screen: one layer `top` surface over the first
//! output (clear of the bar), a dimmed backdrop with the window centred in
//! it, that takes the keyboard while shown. The surface and keyboard are
//! made on show and destroyed on hide, so a closed window holds neither. A
//! click on the backdrop closes the window.

const std = @import("std");
const Screen = @import("../overlays/overlay_screen.zig").Screen;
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
const catalog = @import("catalog.zig");
const settings_layout = @import("settings_layout.zig");
const settings_painter = @import("settings_painter.zig");
const settings_window = @import("settings_window.zig");

const View = settings_window.View;
const Layout = settings_layout.Layout;

/// Compositor rules can match the window by this name.
const namespace = "ryoku-settings";
/// The window appears on the first output.
const output_index = 0;
/// Keeps clear of the bar's exclusive zone.
const respect_other_zones = 0;
/// Used for scrolling before the surface has a size: the named window size.
const default_heights = heightsOf(Layout.compute(settings_layout.window_width, settings_layout.window_height, .{}));

fn heightsOf(layout: Layout) settings_window.Heights {
    return .{ .sections = layout.sidebar.height, .rows = layout.pane.height };
}

/// The surface and keyboard while the window is shown.
const OpenSurface = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
    /// Null when the keyboard could not be opened; the pointer still works.
    keyboard: ?*Keyboard,
};

/// The settings window's surface. Make with `.{}`; free with `deinit`
/// before closing the connection.
pub const Panel = struct {
    /// Draws no icons from the overlay set's own icon font.
    pub const uses_own_icon_font = false;

    allocator: std.mem.Allocator = undefined,
    open: ?OpenSurface = null,
    /// What is shown; null while hidden.
    view: ?View = null,
    /// Set when what is shown changed; cleared once it is on screen.
    dirty: bool = false,
    /// Set when the compositor destroyed the surface; see `takeCompositorClosed`.
    compositor_closed: bool = false,

    /// Removes the window from the screen.
    pub fn deinit(self: *Panel) void {
        self.closeSurface();
    }

    /// Shows `view`, or hides the window when it is null. A failure is
    /// logged; the window then stays off screen until the next change.
    pub fn show(self: *Panel, screen: Screen, view: ?View) void {
        self.allocator = screen.allocator;
        self.view = view;
        if (view == null) return self.closeSurface();
        self.dirty = true;
        self.openSurface(screen.connection) catch |err| {
            std.log.warn("settings: cannot open the window: {s}", .{@errorName(err)});
        };
    }

    fn openSurface(self: *Panel, connection: *const Connection) !void {
        if (self.open != null or connection.outputCount() == 0) return;
        const surface = try LayerSurface.create(self.allocator, connection, output_index, .{
            .namespace = namespace,
            .width = 0,
            .height = 0,
            .exclusive_zone = respect_other_zones,
            .anchors = .{ .top = true, .bottom = true, .left = true, .right = true },
            .layer = .top,
            .keyboard = .exclusive,
        });
        errdefer surface.destroy();
        const keyboard = Keyboard.create(self.allocator, connection) catch |err| blk: {
            std.log.warn("settings: no keyboard: {s}", .{@errorName(err)});
            break :blk null;
        };
        self.open = .{
            .surface = surface,
            .buffers = BufferPair.init(self.allocator, connection, .translucent),
            .keyboard = keyboard,
        };
    }

    fn closeSurface(self: *Panel) void {
        var open = self.open orelse return;
        if (open.keyboard) |keyboard| keyboard.destroy();
        // The surface goes first, so the buffers are no longer shown when freed.
        open.surface.destroy();
        open.buffers.deinit();
        self.open = null;
    }

    /// True once after the compositor closed the surface.
    pub fn takeCompositorClosed(self: *Panel) bool {
        const was_closed = self.compositor_closed;
        self.compositor_closed = false;
        return was_closed;
    }

    /// Animation frames drawn so far, for the exit log: none, as it does
    /// not animate.
    pub fn frameCount(_: *const Panel) u64 {
        return 0;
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

    /// True when `surface` is the window's.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        const own = self.surfaceId() orelse return false;
        return own == surface;
    }

    /// How tall the section list and the page are on screen, for scrolling.
    pub fn heights(self: *const Panel) settings_window.Heights {
        const layout = self.currentLayout() orelse return default_heights;
        return heightsOf(layout);
    }

    /// What the pointer at `x`, `y` on the surface is over.
    pub fn hitAt(self: *const Panel, x: f64, y: f64) settings_layout.Hit {
        const layout = self.currentLayout() orelse return .outside;
        const view = self.view orelse return .outside;
        return layout.hitAt(x, y, view.stops.slice(), catalog.sections.len);
    }

    fn currentLayout(self: *const Panel) ?Layout {
        const open = self.open orelse return null;
        const view = self.view orelse return null;
        const size = open.surface.size() orelse return null;
        return Layout.compute(size.width, size.height, view.scroll);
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

    /// Draws the window when the compositor asked or what it shows changed.
    pub fn update(self: *Panel, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        const open = if (self.open) |*surface| surface else return;
        if (open.surface.closed) {
            self.closeSurface();
            self.compositor_closed = true;
            return;
        }
        if (!open.surface.needs_draw and !self.dirty) return;
        const view = if (self.view) |*shown| shown else return;
        const layout = self.currentLayout() orelse return;
        const size = open.surface.size() orelse return;
        const buffer = try open.buffers.acquire(size.width, size.height) orelse return;
        const kit = paint_kit.Kit{ .font = font, .icons = icons, .big_icons = null, .palette = palette };
        try settings_painter.draw(kit, buffer.canvas(), layout, view);
        try open.surface.present(buffer);
        self.dirty = false;
    }
};

// Creating a surface needs a compositor; the headless check covers it.
test {
    std.testing.refAllDecls(Panel);
}
