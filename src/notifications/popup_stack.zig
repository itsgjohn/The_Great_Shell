// SPDX-License-Identifier: GPL-3.0-or-later
//! The notification popups on screen: one overlay layer surface in the
//! configured corner holding the cards stacked, newest nearest the corner.
//! The surface is made when the first popup appears and destroyed when the
//! last one goes, so with no popups nothing is held. It grows and shrinks
//! with the stack. With animation on, each new card slides in and fades in.

const std = @import("std");
const Screen = @import("../overlays/overlay_screen.zig").Screen;
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Connection = @import("../wayland/connection.zig").Connection;
const layer_surface = @import("../wayland/layer_surface.zig");
const LayerSurface = layer_surface.LayerSurface;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const pointer_gesture = @import("../overlays/pointer_gesture.zig");
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const card_widget = @import("../popout/widgets/card.zig");
const Animator = @import("../anim/animator.zig").Animator;
const Tween = @import("../anim/tween.zig").Tween;
const easing = @import("../anim/easing.zig");
const durations = @import("../anim/durations.zig");
const monotonic = @import("../anim/monotonic.zig");
const popup_view = @import("popup_view.zig");
const layout = @import("card_layout.zig");
const card_painter = @import("card_painter.zig");
const popup_motion = @import("popup_motion.zig");

const Card = popup_view.Card;
const log = std.log.scoped(.notifications);

/// Compositor rules can match the popups by this name.
const namespace = "ryoku-notifications";
/// Space between the stack and the screen edges of its corner.
pub const corner_margin = 12;
/// Space between two cards.
pub const card_gap = 8;
/// The popups appear on the first output.
const output_index = 0;

/// What the popups should show.
pub const Popups = struct {
    corner: schema.NotificationCorner = .top_right,
    /// Newest first.
    cards: []const Card = &.{},
};

/// One card on screen.
const Shown = struct {
    card: Card,
    shape: layout.Shape,
    /// How far it has appeared, moving; null once in place (always with
    /// animation off).
    appear: ?Tween,
};

/// The surface while there are popups.
const OpenSurface = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
};

/// The popups. Make with `.{}`; free with `deinit` before closing the
/// connection.
pub const PopupStack = struct {
    /// Draws no icons from the overlay set's own icon font.
    pub const uses_own_icon_font = false;
    /// Never takes the keyboard.
    pub const takes_keyboard = false;

    allocator: std.mem.Allocator = undefined,
    open: ?OpenSurface = null,
    corner: schema.NotificationCorner = .top_right,
    shown: std.ArrayList(Shown) = .empty,
    animator: Animator = .{ .settings = .{}, .surface_name = "notifications" },
    /// Set when what is shown changed; cleared once it is on screen.
    dirty: bool = false,
    /// Animation frames of surfaces already closed, for the exit log.
    closed_frames: u64 = 0,

    /// Removes the popups and frees everything.
    pub fn deinit(self: *PopupStack) void {
        self.closeSurface();
        self.shown.deinit(self.allocator);
    }

    /// Takes the popups to show. The surface is made, resized or closed to
    /// match. Failures are logged; the popups then stay off until the next
    /// change. The screen's font measures the bodies.
    pub fn show(self: *PopupStack, screen: Screen, popups: Popups) void {
        self.allocator = screen.allocator;
        self.animator.settings = screen.animation;
        if (popups.cards.len == 0) {
            self.closeSurface();
            self.shown.clearRetainingCapacity();
            return;
        }
        if (popups.corner != self.corner) self.closeSurface();
        self.corner = popups.corner;
        self.takeCards(screen.font, popups.cards) catch |err| {
            log.warn("notifications: cannot show popups: {s}", .{@errorName(err)});
            return;
        };
        self.placeSurface(screen.connection) catch |err| {
            log.warn("notifications: cannot open the popup surface: {s}", .{@errorName(err)});
        };
    }

    // Replaces the shown cards, keeping the appear tween of cards already
    // there and starting one for new cards.
    fn takeCards(self: *PopupStack, font: *Font, cards: []const Card) !void {
        var fresh: std.ArrayList(Shown) = .empty;
        errdefer fresh.deinit(self.allocator);
        try fresh.ensureTotalCapacity(self.allocator, cards.len);
        const now = monotonic.nowMs();
        for (cards) |*card| {
            const old = self.find(card.id);
            const appear = if (old) |previous| previous.appear else self.animator.start("notification in", 0, 1, durations.notification_in_ms, easing.standard, now);
            fresh.appendAssumeCapacity(.{ .card = card.*, .shape = shapeOf(font, card), .appear = appear });
        }
        if (!self.sameCards(fresh.items)) self.dirty = true;
        self.shown.deinit(self.allocator);
        self.shown = fresh;
    }

    fn find(self: *const PopupStack, id: u32) ?*const Shown {
        for (self.shown.items) |*shown| {
            if (shown.card.id == id) return shown;
        }
        return null;
    }

    fn sameCards(self: *const PopupStack, cards: []const Shown) bool {
        if (cards.len != self.shown.items.len) return false;
        for (cards, self.shown.items) |new, old| {
            if (new.card.id != old.card.id or new.card.revision != old.card.revision) return false;
            if (!std.meta.eql(new.shape, old.shape)) return false;
        }
        return true;
    }

    // Opens the surface at the stack's height, or asks for that height.
    fn placeSurface(self: *PopupStack, connection: *const Connection) !void {
        const height = self.stackHeight();
        if (self.open) |*open| {
            const current = open.surface.size() orelse return;
            if (current.height != height) open.surface.requestSize(layout.width, height);
            return;
        }
        if (connection.outputCount() == 0) return;
        const surface = try LayerSurface.create(self.allocator, connection, output_index, .{
            .namespace = namespace,
            .width = layout.width,
            .height = height,
            .exclusive_zone = 0,
            .anchors = anchorsFor(self.corner),
            .margins = marginsFor(self.corner),
            .layer = .overlay,
        });
        self.open = .{ .surface = surface, .buffers = BufferPair.init(self.allocator, connection, .translucent) };
        self.dirty = true;
    }

    fn closeSurface(self: *PopupStack) void {
        var open = self.open orelse return;
        // The surface goes first, so the buffers are no longer shown when freed.
        open.surface.destroy();
        open.buffers.deinit();
        self.open = null;
        self.closed_frames += self.animator.frames;
        self.animator.frames = 0;
    }

    /// The id pointer events use for the surface, or null without one.
    pub fn surfaceId(self: *const PopupStack) ?SurfaceId {
        const open = self.open orelse return null;
        return open.surface.id();
    }

    /// True when `id` is the popups' surface.
    pub fn isSurface(self: *const PopupStack, id: SurfaceId) bool {
        const own = self.surfaceId() orelse return false;
        return own == id;
    }

    /// Animation frames drawn so far, for the exit log.
    pub fn frameCount(self: *const PopupStack) u64 {
        return self.closed_frames + self.animator.frames;
    }

    /// Repaints on the next `update`, for a new palette.
    pub fn markDirty(self: *PopupStack) void {
        self.dirty = true;
    }

    /// Draws the cards when the compositor asked, they changed or an
    /// animation frame is due.
    pub fn update(self: *PopupStack, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        const open = if (self.open) |*surface| surface else return;
        if (open.surface.closed) return self.closeSurface();
        if (!open.surface.needs_draw and !self.dirty and !open.surface.frameReady()) return;
        const size = open.surface.size() orelse return;
        // A resize is on its way; drawing waits for its configure.
        if (size.height != self.stackHeight() or size.width != layout.width) return;
        const buffer = try open.buffers.acquire(size.width, size.height) orelse return;
        const canvas = buffer.canvas();
        @memset(canvas.pixels, 0);
        const now = monotonic.nowMs();
        const kit = paint_kit.Kit{ .font = font, .icons = icons, .big_icons = null, .palette = palette };
        var moving = false;
        for (self.shown.items, 0..) |*shown, index| {
            const progress = if (shown.appear) |tween| tween.valueAt(now) else 1;
            if (shown.appear) |tween| moving = moving or !tween.done(now);
            const band = bandOf(canvas, self.cardTop(index), shown.shape.height());
            try card_painter.draw(kit, band, &shown.card, shown.shape);
            card_widget.finish(band);
            popup_motion.apply(band, progress, slideEdge(self.corner));
        }
        if (self.animator.frameDrawn(moving, now)) try open.surface.requestFrame();
        if (!moving) self.settle();
        try open.surface.present(buffer);
        self.dirty = false;
    }

    // Every card is in place, so the finished tweens go.
    fn settle(self: *PopupStack) void {
        for (self.shown.items) |*shown| shown.appear = null;
    }

    /// What a left click on a popup asks for; null when the pointer is
    /// elsewhere, did anything else or hit no card.
    pub fn pointerInput(self: *const PopupStack, at: pointer_gesture.PointerAt, gesture: pointer_gesture.Gesture) ?popup_view.Click {
        if (!self.isSurface(at.surface)) return null;
        const code = switch (gesture) {
            .press => |code| code,
            .hover, .release, .scroll, .leave => return null,
        };
        if (code != pointer_gesture.left_button) return null;
        return self.clickAt(at.x, at.y);
    }

    /// What a click at `x`, `y` (surface pixels) asks for, if anything.
    pub fn clickAt(self: *const PopupStack, x: f64, y: f64) ?popup_view.Click {
        for (self.shown.items, 0..) |*shown, index| {
            const top: f64 = @floatFromInt(self.cardTop(index));
            const height: f64 = @floatFromInt(shown.shape.height());
            if (y < top or y >= top + height) continue;
            return switch (shown.shape.hitAt(x, y - top)) {
                .close => .{ .dismiss = shown.card.id },
                .button => |button| shown.card.buttonClick(button),
                .body => shown.card.bodyClick(),
            };
        }
        return null;
    }

    fn stackHeight(self: *const PopupStack) u32 {
        var height: u32 = 0;
        for (self.shown.items, 0..) |shown, index| {
            if (index > 0) height += card_gap;
            height += shown.shape.height();
        }
        return height;
    }

    // Top of card `index`: newest nearest the corner, so a bottom corner
    // stacks upwards.
    fn cardTop(self: *const PopupStack, index: usize) u32 {
        var above: u32 = 0;
        for (self.shown.items[0..index]) |shown| above += shown.shape.height() + card_gap;
        if (!isBottom(self.corner)) return above;
        return self.stackHeight() - above - self.shown.items[index].shape.height();
    }
};

fn shapeOf(font: *Font, card: *const Card) layout.Shape {
    const kit = paint_kit.Kit{ .font = font, .icons = null, .big_icons = null, .palette = &theme.Palette{} };
    // A body that cannot be measured gets the most room it may take.
    const body_lines = card_painter.bodyLineCount(kit, card) catch layout.max_body_lines;
    return .{ .body_lines = body_lines, .button_count = card.button_count };
}

// The rows of `canvas` from `top` that one card takes.
fn bandOf(canvas: Canvas, top: u32, height: u32) Canvas {
    const first = @as(usize, top) * canvas.width;
    return .{ .pixels = canvas.pixels[first..][0 .. @as(usize, height) * canvas.width], .width = canvas.width, .height = height };
}

fn isBottom(corner: schema.NotificationCorner) bool {
    return corner == .bottom_left or corner == .bottom_right;
}

fn isRight(corner: schema.NotificationCorner) bool {
    return corner == .top_right or corner == .bottom_right;
}

fn slideEdge(corner: schema.NotificationCorner) popup_motion.Edge {
    return if (isRight(corner)) .right else .left;
}

fn anchorsFor(corner: schema.NotificationCorner) layer_surface.Anchors {
    return .{ .top = !isBottom(corner), .bottom = isBottom(corner), .left = !isRight(corner), .right = isRight(corner) };
}

// The compositor keeps the stack off the bar's zone, so the margin is
// measured from the bar on its edge.
fn marginsFor(corner: schema.NotificationCorner) layer_surface.Margins {
    var margins = layer_surface.Margins{};
    if (isBottom(corner)) margins.bottom = corner_margin else margins.top = corner_margin;
    if (isRight(corner)) margins.right = corner_margin else margins.left = corner_margin;
    return margins;
}

const testing = std.testing;

fn testStack(corner: schema.NotificationCorner, heights_from_lines: []const usize) !PopupStack {
    var stack = PopupStack{ .allocator = testing.allocator, .corner = corner };
    for (heights_from_lines, 0..) |lines, index| {
        try stack.shown.append(testing.allocator, .{
            .card = .{ .id = @intCast(index + 1), .revision = 1 },
            .shape = .{ .body_lines = lines, .button_count = 0 },
            .appear = null,
        });
    }
    return stack;
}

test "cards stack from the corner with gaps" {
    var stack = try testStack(.top_right, &.{ 0, 2 });
    defer stack.deinit();
    const first: layout.Shape = .{ .body_lines = 0, .button_count = 0 };
    const second: layout.Shape = .{ .body_lines = 2, .button_count = 0 };
    try testing.expectEqual(first.height() + card_gap + second.height(), stack.stackHeight());
    try testing.expectEqual(@as(u32, 0), stack.cardTop(0));
    try testing.expectEqual(first.height() + card_gap, stack.cardTop(1));
}

test "in a bottom corner the newest card is at the bottom" {
    var stack = try testStack(.bottom_left, &.{ 0, 0 });
    defer stack.deinit();
    try testing.expectEqual(stack.stackHeight() - stack.shown.items[0].shape.height(), stack.cardTop(0));
    try testing.expectEqual(@as(u32, 0), stack.cardTop(1));
}

test "clicks reach the card under them" {
    var stack = try testStack(.top_right, &.{ 0, 0 });
    defer stack.deinit();
    const second_top: f64 = @floatFromInt(stack.cardTop(1));
    try testing.expectEqual(popup_view.Click{ .dismiss = 2 }, stack.clickAt(layout.text_x, second_top + layout.summary_top).?);
    const close_x: f64 = @floatFromInt(layout.closeSpotX() + 2);
    try testing.expectEqual(popup_view.Click{ .dismiss = 1 }, stack.clickAt(close_x, layout.padding + 2).?);
    try testing.expect(stack.clickAt(1, second_top - 2) == null);
}

test "each corner anchors to its own edges" {
    const anchors = anchorsFor(.bottom_left);
    try testing.expect(anchors.bottom and anchors.left and !anchors.top and !anchors.right);
    try testing.expectEqual(@as(i32, corner_margin), marginsFor(.top_right).right);
    try testing.expectEqual(popup_motion.Edge.left, slideEdge(.top_left));
}

test "no popups hold no surface" {
    var stack = PopupStack{ .allocator = testing.allocator };
    defer stack.deinit();
    // With no cards nothing reaches Wayland or the font.
    const screen: Screen = .{ .allocator = testing.allocator, .io = testing.io, .connection = undefined, .font = undefined, .library = undefined, .animation = .{} };
    stack.show(screen, .{});
    try testing.expect(stack.surfaceId() == null);
}
