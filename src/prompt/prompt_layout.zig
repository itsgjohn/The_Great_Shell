// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the parts of the prompt card sit on its full-screen surface, and
//! what a pointer position is over. The card is centred; from the top it
//! holds a lock icon, the title, a message line, a detail line, the password
//! field or fields, an optional checkbox, an error line and the Cancel and
//! OK buttons. Pure geometry.

const std = @import("std");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");

const Rect = shapes.Rect;

/// Most password fields a card has (a new password and its confirmation).
pub const max_fields = 2;

/// Card size and spacing, in pixels.
pub const card_width = 460;
pub const card_padding = 24;
pub const icon_size = 56;
pub const row_height = 28;
pub const title_height = 32;
pub const field_height = 48;
pub const field_gap = 8;
pub const choice_height = 32;
pub const button_height = 44;
pub const button_width = 130;
pub const button_gap = 12;
pub const section_gap = 12;

/// What the card needs room for.
pub const Shape = struct {
    /// Password fields drawn: none for a yes/no question.
    field_count: usize = 1,
    /// A checkbox row is drawn.
    has_choice: bool = false,
};

/// What a pointer position is over.
pub const Hit = union(enum) {
    /// The dimmed backdrop: a click cancels the prompt.
    outside,
    /// The card, but nothing that reacts.
    card,
    /// The password field with this index.
    field: usize,
    choice,
    cancel,
    ok,
};

/// The placed parts for one surface size and card shape.
pub const Layout = struct {
    card: Rect,
    icon: Rect,
    title: Rect,
    message: Rect,
    detail: Rect,
    fields: [max_fields]Rect,
    field_count: usize,
    choice: Rect,
    has_choice: bool,
    error_line: Rect,
    cancel: Rect,
    ok: Rect,

    /// Places the card, centred, on a `surface_width` x `surface_height`
    /// surface.
    pub fn compute(surface_width: u32, surface_height: u32, shape: Shape) Layout {
        const inner_width = card_width - 2 * card_padding;
        const height = cardHeight(shape);
        const left: i32 = @intCast((surface_width -| card_width) / 2);
        const top: i32 = @intCast((surface_height -| height) / 2);
        const inner_left = left + card_padding;
        var cursor = Cursor{ .y = top + card_padding };
        var layout: Layout = undefined;
        layout.card = .{ .x = left, .y = top, .width = card_width, .height = height };
        layout.icon = .{
            .x = left + (card_width - icon_size) / 2,
            .y = cursor.take(icon_size + section_gap),
            .width = icon_size,
            .height = icon_size,
        };
        layout.title = row(inner_left, cursor.take(title_height), inner_width, title_height);
        layout.message = row(inner_left, cursor.take(row_height), inner_width, row_height);
        layout.detail = row(inner_left, cursor.take(row_height + section_gap), inner_width, row_height);
        layout.field_count = shape.field_count;
        layout.fields = @splat(.{ .x = 0, .y = 0, .width = 0, .height = 0 });
        for (0..shape.field_count) |index| {
            layout.fields[index] = row(inner_left, cursor.take(field_height + field_gap), inner_width, field_height);
        }
        layout.has_choice = shape.has_choice;
        layout.choice = row(inner_left, cursor.y, inner_width, choice_height);
        if (shape.has_choice) _ = cursor.take(choice_height);
        layout.error_line = row(inner_left, cursor.take(row_height + section_gap), inner_width, row_height);
        const buttons_top = cursor.y;
        const right = left + card_width - card_padding;
        layout.ok = row(right - button_width, buttons_top, button_width, button_height);
        layout.cancel = row(layout.ok.x - button_gap - button_width, buttons_top, button_width, button_height);
        return layout;
    }

    /// What the pointer at `x`, `y` is over.
    pub fn hitAt(self: Layout, x: f64, y: f64) Hit {
        if (!paint_kit.rectContains(self.card, x, y)) return .outside;
        if (paint_kit.rectContains(self.ok, x, y)) return .ok;
        if (paint_kit.rectContains(self.cancel, x, y)) return .cancel;
        if (self.has_choice and paint_kit.rectContains(self.choice, x, y)) return .choice;
        for (0..self.field_count) |index| {
            if (paint_kit.rectContains(self.fields[index], x, y)) return .{ .field = index };
        }
        return .card;
    }
};

// Hands out rows from the top down.
const Cursor = struct {
    y: i32,

    // Returns the top of a row `step` pixels tall and moves below it.
    fn take(self: *Cursor, step: u32) i32 {
        const top = self.y;
        self.y += @intCast(step);
        return top;
    }
};

fn row(x: i32, y: i32, width: u32, height: u32) Rect {
    return .{ .x = x, .y = y, .width = width, .height = height };
}

/// The card's height for `shape`: every row from the icon to the buttons.
pub fn cardHeight(shape: Shape) u32 {
    var height: u32 = 2 * card_padding;
    height += icon_size + section_gap;
    height += title_height + row_height + row_height + section_gap;
    height += @intCast(shape.field_count * (field_height + field_gap));
    if (shape.has_choice) height += choice_height;
    height += row_height + section_gap;
    height += button_height;
    return height;
}

test "the card is centred and its rows do not overlap" {
    const layout = Layout.compute(1280, 720, .{ .field_count = 2, .has_choice = true });
    try std.testing.expectEqual(@as(i32, (1280 - card_width) / 2), layout.card.x);
    try std.testing.expectEqual(@as(i32, @intCast((720 - layout.card.height) / 2)), layout.card.y);
    try std.testing.expect(layout.title.y >= layout.icon.y + icon_size);
    try std.testing.expect(layout.fields[1].y >= layout.fields[0].y + field_height);
    try std.testing.expect(layout.choice.y >= layout.fields[1].y + field_height);
    try std.testing.expect(layout.error_line.y >= layout.choice.y + choice_height);
    try std.testing.expect(layout.ok.y >= layout.error_line.y + row_height);
}

test "the buttons end inside the card" {
    const layout = Layout.compute(1280, 720, .{});
    const card_bottom = layout.card.y + @as(i32, @intCast(layout.card.height));
    try std.testing.expectEqual(card_bottom - card_padding, layout.ok.y + button_height);
    try std.testing.expect(layout.cancel.x + button_width < layout.ok.x);
}

test "a position is over the backdrop, a button, a field or the card" {
    const layout = Layout.compute(1280, 720, .{});
    try std.testing.expectEqual(Hit.outside, layout.hitAt(5, 5));
    try std.testing.expectEqual(Hit.ok, layout.hitAt(@floatFromInt(layout.ok.x + 5), @floatFromInt(layout.ok.y + 5)));
    try std.testing.expectEqual(Hit.cancel, layout.hitAt(@floatFromInt(layout.cancel.x + 5), @floatFromInt(layout.cancel.y + 5)));
    const in_field = layout.hitAt(@floatFromInt(layout.fields[0].x + 5), @floatFromInt(layout.fields[0].y + 5));
    try std.testing.expectEqual(Hit{ .field = 0 }, in_field);
    try std.testing.expectEqual(Hit.card, layout.hitAt(@floatFromInt(layout.title.x + 5), @floatFromInt(layout.title.y + 5)));
}

test "a yes or no question has no field and a checkbox row only when asked" {
    const without = cardHeight(.{ .field_count = 0 });
    const with_field = cardHeight(.{ .field_count = 1 });
    try std.testing.expectEqual(@as(u32, field_height + field_gap), with_field - without);
    try std.testing.expectEqual(@as(u32, choice_height), cardHeight(.{ .has_choice = true }) - with_field);
}
