// SPDX-License-Identifier: GPL-3.0-or-later
//! The dock on screen: the dock surface, the trigger strip of a hidden
//! auto-hiding dock, the tooltip and the right-click menu, each a layer
//! surface that exists only while shown. With animation on the dock slides
//! off its edge when it hides and back when it shows.

const std = @import("std");
const Screen = @import("../overlays/overlay_screen.zig").Screen;
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Connection = @import("../wayland/connection.zig").Connection;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const pointer_gesture = @import("../overlays/pointer_gesture.zig");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const Animator = @import("../anim/animator.zig").Animator;
const Tween = @import("../anim/tween.zig").Tween;
const easing = @import("../anim/easing.zig");
const durations = @import("../anim/durations.zig");
const monotonic = @import("../anim/monotonic.zig");
const dock_layout = @import("dock_layout.zig");
const dock_menu = @import("dock_menu.zig");
const dock_painter = @import("dock_painter.zig");
const placement = @import("dock_placement.zig");
const dock_input = @import("dock_input.zig");
const SurfaceSlot = @import("surface_slot.zig").SurfaceSlot;

const View = dock_painter.View;
const Rect = shapes.Rect;

/// A tooltip or menu surface and what it was made for, so it is made again
/// when the item, the dock's length or the box changes.
const Popup = struct {
    slot: SurfaceSlot,
    item: usize,
    dock_length: u32,
    box: Rect,
};

/// The dock's surfaces. Make with `.{}`; free with `deinit` before closing
/// the connection.
pub const Panel = struct {
    /// Draws no icons from the overlay set's own icon font.
    pub const uses_own_icon_font = false;
    /// Never takes the keyboard.
    pub const takes_keyboard = false;

    allocator: std.mem.Allocator = undefined,
    connection: ?*const Connection = null,
    view: ?View = null,
    dock: ?SurfaceSlot = null,
    /// The exclusive zone the dock surface was made with.
    dock_reserves: bool = false,
    trigger: ?SurfaceSlot = null,
    tooltip: ?Popup = null,
    menu: ?Popup = null,
    /// How far off its edge the plate is (0 in place, 1 gone) while moving.
    slide: ?Tween = null,
    /// True while the plate slides off; the dock surface goes at the end.
    sliding_out: bool = false,
    animator: Animator = .{ .settings = .{}, .surface_name = "dock" },
    dirty: bool = false,

    /// Removes every dock surface.
    pub fn deinit(self: *Panel) void {
        self.closeAll();
    }

    /// Animation frames drawn, for the exit log.
    pub fn frameCount(self: *const Panel) u64 {
        return self.animator.frames;
    }

    /// Repaints on the next `update`, for a new palette.
    pub fn markDirty(self: *Panel) void {
        self.dirty = true;
    }

    /// Shows `view`, or removes the dock when null. The screen's font measures the
    /// tooltip. Surfaces that cannot be made are logged and left off.
    pub fn show(self: *Panel, screen: Screen, view: ?View) void {
        self.allocator = screen.allocator;
        self.connection = screen.connection;
        self.animator.settings = screen.animation;
        self.view = view;
        const shown = view orelse {
            self.closeAll();
            return;
        };
        if (shown.items.len == 0 or screen.connection.outputCount() == 0) {
            self.closeAll();
            return;
        }
        self.dirty = true;
        self.placeDock(shown);
        self.placeTooltip(shown, screen.font);
        self.placeMenu(shown);
    }

    /// What the pointer did on a dock surface, as the dock's input; null
    /// when the pointer is elsewhere or the gesture means nothing here.
    pub fn pointerInput(self: *const Panel, at: pointer_gesture.PointerAt, gesture: pointer_gesture.Gesture) ?dock_input.PointerInput {
        if (gesture == .leave) {
            const place = self.placeOf(at.surface) orelse return null;
            return .{ .leave = place };
        }
        const hit = self.hitAt(at.surface, at.x, at.y) orelse return null;
        return switch (gesture) {
            .hover => .{ .hover = hit },
            .press => |code| .{ .press = .{ .hit = hit, .button = dockButton(code) orelse return null } },
            .release, .scroll, .leave => null,
        };
    }

    /// What the pointer at `x`, `y` on `surface` is over, or null when it is
    /// not a dock surface.
    pub fn hitAt(self: *const Panel, surface: SurfaceId, x: f64, y: f64) ?dock_input.Hit {
        const view = self.view orelse return null;
        if (self.dock) |slot| {
            if (slot.id() == surface) {
                if (self.sliding_out) return .plate;
                const item = view.layout().itemAt(x, y) orelse return .plate;
                return .{ .item = item };
            }
        }
        if (self.trigger) |slot| {
            if (slot.id() == surface) return .trigger;
        }
        const popup = self.menu orelse return null;
        if (popup.slot.id() != surface) return null;
        const menu = view.menu orelse return .menu;
        const row = dock_menu.rowAt(popup.box, menu.entries.len, x, y) orelse return .menu;
        return .{ .menu_row = row };
    }

    /// Which dock surface `surface` is, or null.
    pub fn placeOf(self: *const Panel, surface: SurfaceId) ?dock_input.Place {
        if (self.dock) |slot| if (slot.id() == surface) return .dock;
        if (self.trigger) |slot| if (slot.id() == surface) return .trigger;
        if (self.menu) |popup| if (popup.slot.id() == surface) return .menu;
        return null;
    }

    /// True when `surface` is one of the dock's, the tooltip included.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        if (self.placeOf(surface) != null) return true;
        const tooltip = self.tooltip orelse return false;
        return tooltip.slot.id() == surface;
    }

    /// Draws the surfaces that need it.
    pub fn update(self: *Panel, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        // Draws no icons; the parameter keeps the overlays' `update` alike.
        _ = icons;
        const view = self.view orelse return;
        const kit = paint_kit.Kit{ .font = font, .icons = null, .big_icons = null, .palette = palette };
        try self.drawDock(kit, view);
        try self.drawTrigger();
        if (self.tooltip) |*popup| {
            if (view.tooltip) |item| {
                if (try popup.slot.bufferToDraw(self.dirty)) |buffer| {
                    try dock_painter.drawTooltip(kit, buffer.canvas(), popup.box, view.items[item].name);
                    try popup.slot.surface.present(buffer);
                }
            }
        }
        if (self.menu) |*popup| {
            if (view.menu) |menu| {
                if (try popup.slot.bufferToDraw(self.dirty)) |buffer| {
                    try dock_painter.drawMenu(kit, buffer.canvas(), popup.box, menu);
                    try popup.slot.surface.present(buffer);
                }
            }
        }
        self.dirty = false;
    }

    fn drawDock(self: *Panel, kit: paint_kit.Kit, view: View) !void {
        const slot = if (self.dock) |*open| open else return;
        if (slot.surface.closed) return self.closeDockQuietly();
        const now = monotonic.nowMs();
        const moving = if (self.slide) |tween| !tween.done(now) else false;
        const buffer = try slot.bufferToDraw(self.dirty or moving) orelse return;
        const fraction = if (self.slide) |tween| tween.valueAt(now) else 0;
        const travel: f32 = @floatFromInt(view.layout().thickness() + dock_layout.edge_margin);
        try dock_painter.drawDock(kit, buffer.canvas(), view, @intFromFloat(@round(fraction * travel)));
        if (self.animator.frameDrawn(moving, now)) try slot.surface.requestFrame();
        try slot.surface.present(buffer);
        if (moving or self.slide == null) return;
        self.slide = null;
        if (!self.sliding_out) return;
        // The pointer left the dock before it began to hide, so nothing
        // points at the surface that goes here.
        self.sliding_out = false;
        self.closeDockQuietly();
        self.openTrigger(view.edge);
    }

    fn drawTrigger(self: *Panel) !void {
        const slot = if (self.trigger) |*open| open else return;
        const buffer = try slot.bufferToDraw(false) orelse return;
        // Fully see-through; it is there only to feel the pointer.
        @memset(buffer.canvas().pixels, 0);
        try slot.surface.present(buffer);
    }

    fn placeDock(self: *Panel, view: View) void {
        if (view.hidden) return self.hideDock(view);
        closeSlot(&self.trigger);
        const layout = view.layout();
        const reserves = view.reserve and !view.auto_hide;
        if (self.dock != null and self.dock_reserves != reserves) closeSlot(&self.dock);
        if (self.dock) |*slot| {
            slot.resize(layout.surfaceSize());
            if (self.sliding_out) _ = self.startSlide(1, 0, "dock in");
            return;
        }
        self.dock = SurfaceSlot.open(self.allocator, self.connection.?, placement.dockOptions(layout, reserves)) catch |err| {
            std.log.warn("dock: cannot open the surface: {s}", .{@errorName(err)});
            return;
        };
        self.dock_reserves = reserves;
        if (view.auto_hide) _ = self.startSlide(1, 0, "dock in");
    }

    fn hideDock(self: *Panel, view: View) void {
        if (self.dock != null) {
            if (self.sliding_out) return;
            if (self.startSlide(0, 1, "dock out")) {
                self.sliding_out = true;
                return;
            }
            closeSlot(&self.dock);
        }
        if (self.trigger == null) self.openTrigger(view.edge);
    }

    // True when a slide started; false with animation off.
    fn startSlide(self: *Panel, from: f32, to: f32, what: []const u8) bool {
        self.sliding_out = false;
        self.slide = self.animator.start(what, from, to, durations.dock_slide_ms, easing.standard, monotonic.nowMs());
        return self.slide != null;
    }

    fn openTrigger(self: *Panel, edge: schema.DockEdge) void {
        self.trigger = SurfaceSlot.open(self.allocator, self.connection.?, placement.triggerOptions(edge)) catch |err| {
            std.log.warn("dock: cannot open the trigger: {s}", .{@errorName(err)});
            return;
        };
    }

    fn placeTooltip(self: *Panel, view: View, font: *Font) void {
        const item = view.tooltip orelse return closePopup(&self.tooltip);
        if (view.hidden or view.menu != null or self.dock == null) return closePopup(&self.tooltip);
        const size = dock_painter.tooltipSize(font, view.items[item].name) catch |err| {
            std.log.warn("dock: cannot measure the tooltip: {s}", .{@errorName(err)});
            return closePopup(&self.tooltip);
        };
        self.placePopup(&self.tooltip, view, item, size, true);
    }

    fn placeMenu(self: *Panel, view: View) void {
        const menu = view.menu orelse return closePopup(&self.menu);
        if (view.hidden or self.dock == null) return closePopup(&self.menu);
        self.placePopup(&self.menu, view, menu.item, dock_menu.boxSize(menu.entries.len), false);
    }

    // Keeps `popup` when it already holds the same box, else makes it anew.
    fn placePopup(self: *Panel, popup: *?Popup, view: View, item: usize, size: dock_layout.Size, click_through: bool) void {
        const layout = view.layout();
        const box = layout.popupBox(item, size);
        if (popup.*) |open| {
            if (open.item == item and open.dock_length == layout.length() and std.meta.eql(open.box, box)) return;
        }
        closePopup(popup);
        var slot = SurfaceSlot.open(self.allocator, self.connection.?, placement.popupOptions(layout, size, click_through)) catch |err| {
            std.log.warn("dock: cannot open a popup: {s}", .{@errorName(err)});
            return;
        };
        if (!click_through) slot.surface.setInputRect(self.connection.?, box.x, box.y, box.width, box.height);
        popup.* = .{ .slot = slot, .item = item, .dock_length = layout.length(), .box = box };
    }

    fn closeDockQuietly(self: *Panel) void {
        closeSlot(&self.dock);
    }

    fn closeAll(self: *Panel) void {
        closeSlot(&self.dock);
        closeSlot(&self.trigger);
        closePopup(&self.tooltip);
        closePopup(&self.menu);
        self.slide = null;
        self.sliding_out = false;
    }
};

fn closeSlot(slot: *?SurfaceSlot) void {
    var open = slot.* orelse return;
    open.close();
    slot.* = null;
}

fn closePopup(popup: *?Popup) void {
    var open = popup.* orelse return;
    open.slot.close();
    popup.* = null;
}

// The dock tells left, middle and right clicks apart; other buttons do nothing.
fn dockButton(code: u32) ?dock_input.Button {
    return switch (code) {
        pointer_gesture.left_button => .left,
        pointer_gesture.middle_button => .middle,
        pointer_gesture.right_button => .right,
        else => null,
    };
}

test "a new panel shows nothing and finds no surface" {
    var panel: Panel = .{};
    defer panel.deinit();
    const surface: SurfaceId = @fromBackingInt(@intCast(1));
    try std.testing.expect(panel.hitAt(surface, 0, 0) == null);
    try std.testing.expect(panel.placeOf(surface) == null);
    try std.testing.expectEqual(@as(u64, 0), panel.frameCount());
}
