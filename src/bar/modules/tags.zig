// SPDX-License-Identifier: GPL-3.0-or-later
//! The tags module: one small mark per Mango tag 1-9, sized and coloured by
//! the tag's state, and the slot under a click.

const std = @import("std");
const theme = @import("../../theme.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const shapes = @import("../../draw/shapes.zig");
const mango_state = @import("../../mango/mango_state.zig");
const Tag = mango_state.Tag;
const Animator = @import("../../anim/animator.zig").Animator;
const Tween = @import("../../anim/tween.zig").Tween;
const easing = @import("../../anim/easing.zig");
const durations = @import("../../anim/durations.zig");
const PaintContext = @import("paint_context.zig").PaintContext;

/// Number of tag slots shown.
pub const slot_count = mango_state.max_tags;
/// Width of one slot; the mark is centred in it.
pub const tag_pitch = 26;
/// Width of the whole module.
pub const width: u32 = slot_count * tag_pitch;
const module_width = width;
/// Height of every mark; half of it rounds the ends.
pub const mark_height = 6;
/// Mark widths by state.
pub const empty_width = 6;
pub const occupied_width = 12;
pub const active_width = 22;
pub const urgent_width = 12;
/// How far an empty mark moves from the pill colour towards
/// `on_surface_variant`: 68% of the way, out of 255.
pub const empty_mix_amount = 173;

/// The tags module of one bar: the tags of the bar's monitor and the
/// active mark's slide between two of them.
pub const Tags = struct {
    slots: [slot_count]Tag = @splat(.{}),
    /// The active mark's position in tag slots while it slides to another
    /// tag; null when it rests (always, with animation off).
    slide: ?Tween = null,

    /// Keeps `slots` and returns true when they differ from the ones shown.
    /// A changed active tag starts the mark sliding on `animator`.
    pub fn take(self: *Tags, slots: [slot_count]Tag, animator: *Animator, now_ms: i64) bool {
        if (std.meta.eql(slots, self.slots)) return false;
        const was_active = activeSlot(&self.slots);
        self.slots = slots;
        self.startSlide(was_active, animator, now_ms);
        return true;
    }

    // Starts the active mark sliding from the tag that was active, from
    // where it is now when it is still on its way from an earlier switch.
    fn startSlide(self: *Tags, was_active: ?u8, animator: *Animator, now_ms: i64) void {
        const to = activeSlot(&self.slots) orelse return;
        const from_slot = was_active orelse return;
        if (from_slot == to) return;
        const from = if (self.slide) |sliding| sliding.valueAt(now_ms) else @as(f32, @floatFromInt(from_slot));
        self.slide = animator.start("tag", from, @floatFromInt(to), durations.tag_slide_ms, easing.standard, now_ms);
    }

    /// Where the sliding active mark is at `now_ms`, in tag slots; null when
    /// it rests on the active tag.
    pub fn slideAt(self: *const Tags, now_ms: i64) ?f32 {
        const sliding = self.slide orelse return null;
        return sliding.valueAt(now_ms);
    }

    /// True while the mark is still sliding at `now_ms`.
    pub fn moving(self: *const Tags, now_ms: i64) bool {
        const sliding = self.slide orelse return false;
        return !sliding.done(now_ms);
    }

    /// Drops the finished slide once nothing moves any more.
    pub fn settle(self: *Tags) void {
        self.slide = null;
    }

    /// Returns how wide the module is.
    pub fn width(self: *const Tags, context: *const PaintContext) u32 {
        _ = self;
        _ = context;
        return module_width;
    }

    /// Draws the marks with the module's left edge at `x`.
    pub fn draw(self: *const Tags, context: *const PaintContext, canvas: Canvas, x: i32) void {
        const palette = context.palette;
        drawMarks(canvas, x, &self.slots, palette, palette.surface_container, self.slideAt(context.now_ms));
    }
};

/// Size and colour of one mark.
pub const Mark = struct { width: u32, colour: theme.Rgb };

/// Returns the mark for `tag`. `pill` is the colour behind the module.
pub fn markFor(tag: Tag, palette: *const theme.Palette, pill: theme.Rgb) Mark {
    if (tag.active) return .{ .width = active_width, .colour = palette.on_surface };
    if (tag.urgent) return .{ .width = urgent_width, .colour = palette.@"error" };
    if (tag.occupied) return .{ .width = occupied_width, .colour = palette.on_surface_variant };
    return .{ .width = empty_width, .colour = pill.mix(palette.on_surface_variant, empty_mix_amount) };
}

/// Returns the slot (0-based) of the active tag, or null when none is.
pub fn activeSlot(tags: *const [slot_count]Tag) ?u8 {
    for (tags, 0..) |tag, index| {
        if (tag.active) return @intCast(index);
    }
    return null;
}

/// Draws the nine marks with the module's left edge at `x`, centred on the
/// middle row of the canvas. `pill` is the colour behind the module.
/// `slide` is where the active mark is on its way between two slots (in
/// slots, so 1.5 is halfway between slot 1 and 2), or null when it rests on
/// the active tag.
pub fn drawMarks(canvas: Canvas, x: i32, tags: *const [slot_count]Tag, palette: *const theme.Palette, pill: theme.Rgb, slide: ?f32) void {
    const top: i32 = @intCast((canvas.height -| mark_height) / 2);
    for (tags, 0..) |shown, index| {
        var tag = shown;
        // The sliding mark is drawn on top, so the active slot shows as inactive.
        if (slide != null) tag.active = false;
        const mark = markFor(tag, palette, pill);
        const slot_x = x + @as(i32, @intCast(index * tag_pitch));
        const rect: shapes.Rect = .{
            .x = slot_x + @as(i32, @intCast((tag_pitch - mark.width) / 2)),
            .y = top,
            .width = mark.width,
            .height = mark_height,
        };
        shapes.fillRoundedRect(canvas, rect, mark_height / 2, mark.colour);
    }
    const position = slide orelse return;
    const left = x + @as(i32, @intFromFloat(@round(position * tag_pitch))) + (tag_pitch - active_width) / 2;
    const moving_mark: shapes.Rect = .{ .x = left, .y = top, .width = active_width, .height = mark_height };
    shapes.fillRoundedRect(canvas, moving_mark, mark_height / 2, palette.on_surface);
}

/// Returns the tag number (1-based) under `x`, measured from the module's
/// left edge, or null when `x` is outside the module.
pub fn hitTest(x: f64) ?u8 {
    if (x < 0 or x >= width) return null;
    const slot: u8 = @intFromFloat(@floor(x / tag_pitch));
    return slot + 1;
}

const testing = std.testing;

test "each state gets its own mark" {
    const palette = theme.Palette{};
    const pill = palette.surface_container;
    try testing.expectEqual(@as(u32, empty_width), markFor(.{}, &palette, pill).width);
    try testing.expectEqual(@as(u32, occupied_width), markFor(.{ .occupied = true }, &palette, pill).width);
    const active = markFor(.{ .active = true, .urgent = true }, &palette, pill);
    try testing.expectEqual(@as(u32, active_width), active.width);
    try testing.expectEqual(palette.on_surface, active.colour);
    try testing.expectEqual(palette.@"error", markFor(.{ .urgent = true, .occupied = true }, &palette, pill).colour);
}

test "an empty mark is a mix of the pill and on_surface_variant" {
    const palette = theme.Palette{};
    const mark = markFor(.{}, &palette, palette.surface_container);
    try testing.expect(!std.meta.eql(mark.colour, palette.surface_container));
    try testing.expect(!std.meta.eql(mark.colour, palette.on_surface_variant));
}

test "a click finds its slot" {
    try testing.expectEqual(@as(?u8, 1), hitTest(0));
    try testing.expectEqual(@as(?u8, 1), hitTest(tag_pitch - 0.5));
    try testing.expectEqual(@as(?u8, 3), hitTest(2 * tag_pitch + 1));
    try testing.expectEqual(@as(?u8, 9), hitTest(width - 1));
    try testing.expectEqual(@as(?u8, null), hitTest(width));
    try testing.expectEqual(@as(?u8, null), hitTest(-1));
}

test "the marks are drawn in the middle row" {
    const canvas_width = width;
    const canvas_height = 36;
    var pixels: [canvas_width * canvas_height]u32 = @splat(0);
    const canvas = Canvas{ .pixels = &pixels, .width = canvas_width, .height = canvas_height };
    const palette = theme.Palette{};
    var tags: [slot_count]Tag = @splat(.{});
    tags[1].active = true;
    drawMarks(canvas, 0, &tags, &palette, palette.surface_container, null);
    const middle_row = canvas_height / 2;
    const active_centre = tag_pitch + tag_pitch / 2;
    try testing.expectEqual(palette.on_surface.toXrgb(), pixels[middle_row * canvas_width + active_centre]);
    try testing.expectEqual(@as(u32, 0), pixels[0]);
}

test "the active slot is found" {
    var tags: [slot_count]Tag = @splat(.{});
    try testing.expectEqual(@as(?u8, null), activeSlot(&tags));
    tags[4].active = true;
    try testing.expectEqual(@as(?u8, 4), activeSlot(&tags));
}

test "a sliding mark is drawn between two slots and the active slot stays plain" {
    const canvas_width = width;
    const canvas_height = 36;
    var pixels: [canvas_width * canvas_height]u32 = @splat(0);
    const canvas = Canvas{ .pixels = &pixels, .width = canvas_width, .height = canvas_height };
    const palette = theme.Palette{};
    var tags: [slot_count]Tag = @splat(.{});
    tags[3].active = true;
    drawMarks(canvas, 0, &tags, &palette, palette.surface_container, 1.5);
    const middle_row = canvas_height / 2;
    const halfway_centre = tag_pitch * 2;
    try testing.expectEqual(palette.on_surface.toXrgb(), pixels[middle_row * canvas_width + halfway_centre]);
    const target_centre = 3 * tag_pitch + tag_pitch / 2;
    try testing.expect(pixels[middle_row * canvas_width + target_centre] != palette.on_surface.toXrgb());
}

test "a new active tag starts the mark sliding, and the same tags ask for nothing" {
    var animator = Animator{ .settings = .{ .enabled = true }, .surface_name = "test" };
    var tags = Tags{};
    var slots: [slot_count]Tag = @splat(.{});
    slots[0].active = true;
    try testing.expect(tags.take(slots, &animator, 0));
    try testing.expect(!tags.take(slots, &animator, 0));
    slots[0].active = false;
    slots[2].active = true;
    try testing.expect(tags.take(slots, &animator, 0));
    try testing.expectEqual(@as(?u8, 2), activeSlot(&tags.slots));
}
