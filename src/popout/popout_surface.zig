// SPDX-License-Identifier: GPL-3.0-or-later
//! One open popout: a layer-shell card under (or, for a bottom bar, above)
//! its trigger module, centred on it and kept on the output. It is made
//! when the popout opens and freed when it closes, so a closed popout costs
//! nothing. It never takes the keyboard. With animation on it unrolls from
//! the bar on open and rolls back up before it goes on close.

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
const popout_kind = @import("popout_kind.zig");
const popout_content = @import("popout_content.zig");
const popout_input = @import("popout_input.zig");
const paint_kit = @import("widgets/paint_kit.zig");
const popout_reveal = @import("popout_reveal.zig");
const Animator = @import("../anim/animator.zig").Animator;
const Tween = @import("../anim/tween.zig").Tween;
const easing = @import("../anim/easing.zig");
const durations = @import("../anim/durations.zig");
const monotonic = @import("../anim/monotonic.zig");
const audio_popout = @import("audio_popout.zig");
const card = @import("widgets/card.zig");
const HoverFade = @import("../anim/hover_fade.zig").HoverFade;
const Glide = @import("../anim/glide.zig").Glide;

/// Compositor rules can match popouts by this name.
const namespace = "ryoku-popout";
/// Space between the bar and the card.
const bar_gap = 6;
/// Least space between the card and the output's left or right edge.
const edge_margin = 6;
/// Height of the large icons a card's main picture uses; opened with the card.
pub const big_icon_pixel_size = 48;

/// A pointer position in card pixels.
pub const Position = struct { x: f64, y: f64 };

/// Where the card goes.
pub const Placement = struct {
    /// The trigger's output, which is also its bar's index.
    output_index: usize,
    /// The card hangs off the same edge as the bar.
    bar_position: schema.BarPosition,
    /// The trigger's middle and the output's width, in bar pixels.
    centre_x: i32,
    output_width: u32,
};

/// The open card. Its fields belong to this file.
pub const PopoutSurface = struct {
    trigger: popout_kind.Trigger,
    surface: *LayerSurface,
    buffers: BufferPair,
    /// Owned by the card and closed with it; null without an icon font.
    big_icons: ?IconSet,
    /// What the card shows, last handed in by `show`.
    data: popout_content.Data = .{},
    /// Set when `data` changed; cleared once it is on screen.
    dirty: bool = true,
    /// The edge the card unrolls from.
    edge: popout_reveal.Edge,
    animator: Animator,
    /// How much of the card shows, moving; null when it is still (fully
    /// shown, or always with animation off).
    reveal: ?Tween = null,
    /// Rolling up after a close; the owner frees it once `gone` is set.
    closing: bool = false,
    gone: bool = false,
    /// The row or button under the pointer, lit while hovered.
    hover: HoverFade = .{},
    /// The audio slider's percent, gliding to each new volume.
    slider: Glide = .{},
    /// False until the first draw, so the first volume shows without a glide.
    drawn_once: bool = false,

    /// Asks the compositor for the card of `trigger`. It draws once
    /// configured, on `update`. Takes `big_icons` over, also on failure.
    /// The caller frees the card with `close`, before closing `connection`.
    pub fn open(
        allocator: std.mem.Allocator,
        connection: *const Connection,
        trigger: popout_kind.Trigger,
        placement: Placement,
        big_icons: ?IconSet,
        animation: schema.Animation,
    ) !PopoutSurface {
        errdefer if (big_icons) |icons| icons.close();
        const card_size = popout_content.size(trigger.kind);
        const left = cardLeft(placement.centre_x, card_size.width, placement.output_width);
        const surface = try LayerSurface.create(allocator, connection, placement.output_index, .{
            .namespace = namespace,
            .width = card_size.width,
            .height = card_size.height,
            .exclusive_zone = 0,
            .anchors = anchorsFor(placement.bar_position),
            .margins = marginsFor(placement.bar_position, left),
        });
        var animator = Animator{ .settings = animation, .surface_name = "popout" };
        const reveal = animator.start("popout open", 0, 1, durations.popout_reveal_ms, easing.standard, monotonic.nowMs());
        return .{
            .trigger = trigger,
            .surface = surface,
            .buffers = BufferPair.init(allocator, connection, .translucent),
            .big_icons = big_icons,
            .edge = edgeFor(placement.bar_position),
            .animator = animator,
            .reveal = reveal,
        };
    }

    /// Starts rolling the card up. Returns false when animation is off (or
    /// nothing was shown yet): the caller then closes the card at once.
    pub fn startClosing(self: *PopoutSurface) bool {
        if (!self.surface.isConfigured()) return false;
        const now = monotonic.nowMs();
        const from = self.shownAt(now);
        self.reveal = self.animator.start("popout close", from, 0, durations.popout_hide_ms, easing.standard_accel, now) orelse return false;
        self.closing = true;
        self.dirty = true;
        return true;
    }

    /// Unrolls a closing card again from where it is, for a popout wanted
    /// again before it was gone. Does nothing to a card that is not closing.
    pub fn reopen(self: *PopoutSurface) void {
        if (!self.closing) return;
        const now = monotonic.nowMs();
        const from = self.shownAt(now);
        self.reveal = self.animator.start("popout open", from, 1, durations.popout_reveal_ms, easing.standard, now);
        self.closing = false;
        self.dirty = true;
    }

    // How much of the card shows at `now_ms`, from 0 to 1.
    fn shownAt(self: *const PopoutSurface, now_ms: i64) f32 {
        const tween = self.reveal orelse return 1;
        return tween.valueAt(now_ms);
    }

    /// Removes the card from the screen and frees what it owns.
    pub fn close(self: *PopoutSurface) void {
        // The surface goes first, so the buffers are no longer shown when freed.
        self.surface.destroy();
        self.buffers.deinit();
        if (self.big_icons) |icons| icons.close();
    }

    /// Returns the id pointer events use for the card's surface.
    pub fn id(self: *const PopoutSurface) SurfaceId {
        return self.surface.id();
    }

    /// Takes what the card shows; it is drawn again on `update` when it
    /// changed.
    pub fn show(self: *PopoutSurface, data: popout_content.Data) void {
        if (std.meta.eql(data, self.data)) return;
        self.data = data;
        self.dirty = true;
        if (self.trigger.kind == .audio) self.followVolume();
    }

    // Glides the slider to the new volume, or sets it when nothing shows yet.
    fn followVolume(self: *PopoutSurface) void {
        const percent: f32 = @floatFromInt(audio_popout.shownPercent(&self.data.audio));
        if (percent == self.slider.resting) return;
        if (!self.drawn_once) {
            self.slider = .{ .resting = percent };
            return;
        }
        self.slider.moveTo(&self.animator, "slider", percent, durations.slider_ms, monotonic.nowMs());
    }

    /// Follows the pointer over the card: `position` is where it is in card
    /// pixels, or null when it is elsewhere. The row or button under it
    /// lights up, drawn on the next `update`.
    pub fn pointAt(self: *PopoutSurface, position: ?Position) void {
        const over = position orelse return self.lightUp(null);
        self.lightUp(popout_content.hoverAt(self.trigger.kind, &self.data, over.x, over.y));
    }

    fn lightUp(self: *PopoutSurface, item: ?u8) void {
        if (self.closing) return;
        if (self.hover.pointAt(&self.animator, "card hover", item, monotonic.nowMs())) self.dirty = true;
    }

    /// Draws the card if the compositor asked, what it shows changed or
    /// the next frame of its animation is due. Sets `gone` once a closing
    /// card has rolled up.
    pub fn update(self: *PopoutSurface, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        if (self.surface.closed) return;
        const now = monotonic.nowMs();
        const revealing = if (self.reveal) |tween| !tween.done(now) else false;
        const moving = revealing or self.hover.moving(now) or self.slider.moving(now);
        if (self.closing and !revealing) {
            _ = self.animator.frameDrawn(false, now);
            self.gone = true;
            return;
        }
        if (!self.surface.needs_draw and !self.dirty and !self.surface.frameReady()) return;
        const size = self.surface.size() orelse return;
        const buffer = try self.buffers.acquire(size.width, size.height) orelse return;
        const canvas = buffer.canvas();
        const kit = paint_kit.Kit{
            .font = font,
            .icons = icons,
            .big_icons = self.big_icons,
            .palette = palette,
            .hover = .{ .item = self.hover.item, .amount = self.hover.amount.at(now) },
            .slider_percent = self.shownVolume(now),
        };
        card.drawBackground(canvas, palette);
        try popout_content.draw(self.trigger.kind, kit, canvas, &self.data);
        popout_reveal.finish(canvas, palette, self.shownAt(now), self.edge);
        if (self.animator.frameDrawn(moving, now)) try self.surface.requestFrame();
        if (!moving) self.settle();
        try self.surface.present(buffer);
        self.dirty = false;
        self.drawn_once = true;
    }

    // Nothing on the card moves any more, so the finished tweens go.
    fn settle(self: *PopoutSurface) void {
        self.reveal = null;
        self.hover.settle();
        self.slider.settle();
    }

    // The slider position to draw: only audio has a slider, and it shows the
    // reading itself unless a glide runs.
    fn shownVolume(self: *const PopoutSurface, now_ms: i64) ?u8 {
        if (self.trigger.kind != .audio or !self.slider.moving(now_ms)) return null;
        return @intFromFloat(@round(std.math.clamp(self.slider.at(now_ms), 0, 100)));
    }

    /// What `input` at `x`, `y` (card pixels) asks for, if anything.
    pub fn actionAt(self: *const PopoutSurface, input: popout_input.Input, x: f64, y: f64) ?popout_input.Action {
        return popout_content.actionAt(self.trigger.kind, &self.data, input, x, y);
    }
};

// Centred under the trigger, then pushed back onto the output.
fn cardLeft(centre_x: i32, card_width: u32, output_width: u32) i32 {
    const wanted = centre_x - @as(i32, @intCast(card_width / 2));
    const rightmost = @as(i32, @intCast(output_width)) - @as(i32, @intCast(card_width)) - edge_margin;
    return @max(edge_margin, @min(wanted, rightmost));
}

fn edgeFor(position: schema.BarPosition) popout_reveal.Edge {
    return switch (position) {
        .top => .top,
        .bottom => .bottom,
    };
}

fn anchorsFor(position: schema.BarPosition) layer_surface.Anchors {
    return switch (position) {
        .top => .{ .top = true, .left = true },
        .bottom => .{ .bottom = true, .left = true },
    };
}

// The compositor keeps the card off the bar's zone, so the gap is all the
// margin it needs on that edge.
fn marginsFor(position: schema.BarPosition, left: i32) layer_surface.Margins {
    return switch (position) {
        .top => .{ .top = bar_gap, .left = left },
        .bottom => .{ .bottom = bar_gap, .left = left },
    };
}

test "a card is centred under its trigger" {
    try std.testing.expectEqual(@as(i32, 500 - 130), cardLeft(500, 260, 1280));
}

test "a card near an edge is kept on the output" {
    try std.testing.expectEqual(@as(i32, edge_margin), cardLeft(20, 260, 1280));
    try std.testing.expectEqual(@as(i32, 1280 - 260 - edge_margin), cardLeft(1270, 260, 1280));
}

test "a card hangs off the bar's edge" {
    try std.testing.expect(anchorsFor(.top).top and !anchorsFor(.top).bottom);
    try std.testing.expectEqual(@as(i32, bar_gap), marginsFor(.bottom, 10).bottom);
    try std.testing.expectEqual(@as(i32, 10), marginsFor(.top, 10).left);
}

// A card needs a compositor, so this only makes sure that the code compiles;
// the popout check shows that it works.
test {
    std.testing.refAllDecls(PopoutSurface);
}
