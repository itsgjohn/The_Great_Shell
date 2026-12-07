// SPDX-License-Identifier: GPL-3.0-or-later
//! The prompt card on screen: one overlay layer surface covering the first
//! output (a dimmed backdrop with the card in it) that takes the keyboard
//! while it is shown. The surface and the keyboard are made on show and
//! destroyed on hide. A click on the backdrop cancels the prompt: covering
//! the output is what lets the shell see that click. Both the polkit agent
//! and the keyring prompter use this one panel.

const std = @import("std");
const Screen = @import("../overlays/overlay_screen.zig").Screen;
const theme = @import("../theme.zig");
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Connection = @import("../wayland/connection.zig").Connection;
const LayerSurface = @import("../wayland/layer_surface.zig").LayerSurface;
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const Keyboard = @import("../wayland/keyboard.zig").Keyboard;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const pointer_gesture = @import("../overlays/pointer_gesture.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const prompt_layout = @import("prompt_layout.zig");
const prompt_painter = @import("prompt_painter.zig");

const View = prompt_painter.View;
const Layout = prompt_layout.Layout;

/// Compositor rules can match the card by this name.
const namespace = "ryoku-prompt";
/// The card appears on the first output.
const output_index = 0;
/// Covers the whole output, bar included, instead of keeping clear of it.
const cover_everything_zone = -1;

/// The surface and keyboard while the card is shown.
const OpenSurface = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
    /// Null when the keyboard could not be opened; the pointer still works.
    keyboard: ?*Keyboard,
};

/// The prompt's surface. Make with `.{}`; free with `deinit` before closing
/// the connection.
pub const Panel = struct {
    /// Draws icons from the overlay set's own icon font when the bars have
    /// none, so the set keeps that font open while this panel is shown.
    pub const uses_own_icon_font = true;
    /// Takes the keyboard while shown: a keyboard overlay.
    pub const takes_keyboard = true;

    allocator: std.mem.Allocator = undefined,
    open: ?OpenSurface = null,
    /// What is shown; null while hidden. Its texts are borrowed from the
    /// prompt source, which keeps them until the next `show`.
    view: ?View = null,
    /// Set when what is shown changed; cleared once it is on screen.
    dirty: bool = false,
    /// Set when the compositor destroyed the surface; see `takeCompositorClosed`.
    compositor_closed: bool = false,

    /// Removes the card from the screen.
    pub fn deinit(self: *Panel) void {
        self.closeSurface();
    }

    /// Shows `view`, or hides the card when it is null. The surface and
    /// keyboard are made on the first show. A failure is logged; the card
    /// then stays off screen until the next change.
    pub fn show(self: *Panel, screen: Screen, view: ?View) void {
        self.allocator = screen.allocator;
        self.view = view;
        if (view == null) return self.closeSurface();
        self.dirty = true;
        self.openSurface(screen) catch |err| {
            std.log.warn("prompt: cannot open the card: {s}", .{@errorName(err)});
        };
    }

    fn openSurface(self: *Panel, screen: Screen) !void {
        const connection = screen.connection;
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
        const keyboard = Keyboard.create(self.allocator, connection, screen.key_repeat) catch |err| blk: {
            std.log.warn("prompt: no keyboard: {s}", .{@errorName(err)});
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

    /// True once after the compositor closed the surface, so the owner of
    /// the card's state can cancel the prompt.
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

    /// True when `surface` is the card's.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        const own = self.surfaceId() orelse return false;
        return own == surface;
    }

    /// What a left click on the prompt hit; null when the pointer is
    /// elsewhere or did anything else (the prompt follows only clicks).
    pub fn pointerInput(self: *const Panel, at: pointer_gesture.PointerAt, gesture: pointer_gesture.Gesture) ?prompt_layout.Hit {
        if (!self.isSurface(at.surface)) return null;
        const code = switch (gesture) {
            .press => |code| code,
            .hover, .release, .scroll, .leave => return null,
        };
        if (code != pointer_gesture.left_button) return null;
        return self.hitAt(at.x, at.y);
    }

    /// What the pointer at `x`, `y` on the surface is over; `outside` before
    /// the surface has a size.
    pub fn hitAt(self: *const Panel, x: f64, y: f64) prompt_layout.Hit {
        const layout = self.currentLayout() orelse return .outside;
        return layout.hitAt(x, y);
    }

    fn currentLayout(self: *const Panel) ?Layout {
        const open = self.open orelse return null;
        const view = self.view orelse return null;
        const size = open.surface.size() orelse return null;
        return Layout.compute(size.width, size.height, view.shape());
    }

    /// The keyboard while shown, for the overlay set's key drain and
    /// repeat timer; null while hidden or when it could not be opened.
    pub fn keyboardInUse(self: *const Panel) ?*Keyboard {
        const open = self.open orelse return null;
        return open.keyboard;
    }

    /// Draws the card when the compositor asked or what it shows changed.
    pub fn update(self: *Panel, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        const open = if (self.open) |*surface| surface else return;
        if (open.surface.closed) {
            self.closeSurface();
            self.compositor_closed = true;
            return;
        }
        if (!open.surface.needs_draw and !self.dirty) return;
        const view = self.view orelse return;
        const layout = self.currentLayout() orelse return;
        const size = open.surface.size() orelse return;
        const buffer = try open.buffers.acquire(size.width, size.height) orelse return;
        const kit = paint_kit.Kit{ .font = font, .icons = icons, .big_icons = null, .palette = palette };
        try prompt_painter.draw(kit, buffer.canvas(), layout, view);
        try open.surface.present(buffer);
        self.dirty = false;
    }
};

// Creating a surface needs a compositor; the headless check covers it.
test {
    std.testing.refAllDecls(Panel);
}
