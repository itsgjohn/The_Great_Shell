// SPDX-License-Identifier: GPL-3.0-or-later
//! Where everything on a notification card goes, and what a click at a
//! point of the card hits. Pure numbers, so the drawing and the clicks
//! always agree and both are tested without a compositor.
//!
//! A card, top to bottom: the icon on the left; beside it the app name and
//! time with the close spot at the right end, the summary, up to two body
//! lines; then, when the sender offered any, a row of action buttons.

const std = @import("std");
const shapes = @import("../draw/shapes.zig");
const close_spot = @import("../popout/widgets/close_spot.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const popup_icon = @import("popup_icon.zig");

/// Width of every card in pixels.
pub const width = 360;
/// Space between the card's edge and its content.
pub const padding = 12;
/// Space between the icon and the text beside it.
const icon_gap = 10;
/// Height of the first text row (app name, time, close spot).
pub const header_height = close_spot.side;
/// Height of the summary and of each body line.
pub const line_height = 20;
/// Most body lines a card shows; the last one is elided.
pub const max_body_lines = 2;
/// Space above the row of action buttons.
const buttons_gap = 8;
/// Height of an action button.
pub const button_height = 28;
/// Space between two action buttons.
const button_spacing = 6;

/// Left edge of the text beside the icon.
pub const text_x = padding + popup_icon.icon_side + icon_gap;
/// Width the text beside the icon may take.
pub const text_width = width - text_x - padding;
/// Top of the summary line.
pub const summary_top = padding + header_height;
/// Top of the first body line.
pub const body_top = summary_top + line_height;

/// What a point of the card is on.
pub const Hit = union(enum) {
    close,
    /// The action button with this index.
    button: usize,
    /// Anywhere else on the card.
    body,
};

/// The parts of a card that change its size.
pub const Shape = struct {
    body_lines: usize,
    button_count: usize,

    /// Height of the card in pixels.
    pub fn height(self: Shape) u32 {
        const content_bottom = @max(padding + popup_icon.icon_side, body_top + self.body_lines * line_height);
        if (self.button_count == 0) return @intCast(content_bottom + padding);
        return @intCast(content_bottom + buttons_gap + button_height + padding);
    }

    /// Top of the button row.
    pub fn buttonsTop(self: Shape) i32 {
        return @intCast(self.height() - padding - button_height);
    }

    /// Where button `index` of `button_count` goes; the buttons share the
    /// card's inner width.
    pub fn button(self: Shape, index: usize) shapes.Rect {
        const count: u32 = @intCast(@max(self.button_count, 1));
        const inner: u32 = width - 2 * padding;
        const button_width = (inner - (count - 1) * button_spacing) / count;
        const left = padding + @as(u32, @intCast(index)) * (button_width + button_spacing);
        return .{ .x = @intCast(left), .y = self.buttonsTop(), .width = button_width, .height = button_height };
    }

    /// What `x`, `y` (card pixels) is on.
    pub fn hitAt(self: Shape, x: f64, y: f64) Hit {
        if (close_spot.hits(closeSpotX(), padding, x, y)) return .close;
        for (0..self.button_count) |index| {
            if (paint_kit.rectContains(self.button(index), x, y)) return .{ .button = index };
        }
        return .body;
    }
};

/// Left edge of the close spot.
pub fn closeSpotX() i32 {
    return width - padding - close_spot.side;
}

/// The square the icon takes.
pub fn iconArea() shapes.Rect {
    return .{ .x = padding, .y = padding, .width = popup_icon.icon_side, .height = popup_icon.icon_side };
}

const testing = std.testing;

test "a card grows with its body and buttons" {
    const bare = Shape{ .body_lines = 0, .button_count = 0 };
    const with_body = Shape{ .body_lines = 2, .button_count = 0 };
    const with_buttons = Shape{ .body_lines = 2, .button_count = 1 };
    try testing.expectEqual(@as(u32, body_top + padding), bare.height());
    try testing.expect(with_body.height() > bare.height());
    try testing.expectEqual(with_body.height() + buttons_gap + button_height, with_buttons.height());
}

test "clicks find the close spot, the buttons and the body" {
    const shape = Shape{ .body_lines = 1, .button_count = 2 };
    try testing.expectEqual(Hit.close, shape.hitAt(@floatFromInt(closeSpotX() + 2), padding + 2));
    const second = shape.button(1);
    const y: f64 = @floatFromInt(second.y + 4);
    try testing.expectEqual(Hit{ .button = 1 }, shape.hitAt(@floatFromInt(second.x + 4), y));
    try testing.expectEqual(Hit{ .button = 0 }, shape.hitAt(padding + 4, y));
    try testing.expectEqual(Hit.body, shape.hitAt(text_x, summary_top + 2));
}

test "buttons share the inner width" {
    const shape = Shape{ .body_lines = 0, .button_count = 3 };
    const last = shape.button(2);
    try testing.expect(last.x + @as(i32, @intCast(last.width)) <= width - padding);
    try testing.expect(last.x + @as(i32, @intCast(last.width)) > width - padding - 3);
}
