// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the power menu's parts sit on its full-screen surface: one panel in
//! the middle holding either the row of five round action buttons with a
//! label under each, or the confirm step's question with two wide buttons.
//! Also says what a pointer position is over. Pure geometry.

const std = @import("std");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const power_state = @import("power_state.zig");

const Rect = shapes.Rect;

/// Space between the panel's edge and its content.
pub const panel_padding = 16;
/// Diameter of an action button.
pub const circle_size = 72;
/// Space between two action buttons.
pub const button_gap = 24;
/// Space between a button's circle and its label, and the label's height.
pub const label_gap = 8;
pub const label_height = 24;
/// The confirm step's question row and its buttons.
pub const question_height = 40;
pub const question_gap = 8;
pub const confirm_button_width = 160;
pub const confirm_button_height = 48;
pub const confirm_button_gap = 16;

/// What a pointer position is over.
pub const Hit = union(enum) {
    /// The dimmed backdrop around the panel: a click closes the menu.
    outside,
    /// The panel but no button.
    panel,
    /// The button with this index, in the current step.
    button: usize,
};

/// The placed parts for one surface size and one step.
pub const Layout = struct {
    panel: Rect,
    /// The question's row; only the confirm step draws it.
    question: Rect,
    /// Each button's area: in the first step the circle with its label, in
    /// the confirm step the wide button. Only `button_count` are used.
    buttons: [power_state.action_count]Rect,
    button_count: usize,

    /// Places the panel, centred, for `mode` on a `surface_width` x
    /// `surface_height` surface. Both steps use the same panel size so it
    /// does not jump when the step changes.
    pub fn compute(surface_width: u32, surface_height: u32, mode: power_state.Mode) Layout {
        const row_width = power_state.action_count * circle_size + (power_state.action_count - 1) * button_gap;
        const row_height = circle_size + label_gap + label_height;
        const width = row_width + 2 * panel_padding;
        const height = row_height + 2 * panel_padding;
        const left: i32 = @intCast((surface_width -| width) / 2);
        const top: i32 = @intCast((surface_height -| height) / 2);
        var layout = Layout{
            .panel = .{ .x = left, .y = top, .width = width, .height = height },
            .question = .{ .x = left + panel_padding, .y = top + panel_padding, .width = row_width, .height = question_height },
            .buttons = undefined,
            .button_count = 0,
        };
        switch (mode) {
            .choose => layout.placeActions(),
            .confirm => layout.placeConfirmButtons(),
        }
        return layout;
    }

    fn placeActions(self: *Layout) void {
        self.button_count = power_state.action_count;
        for (0..power_state.action_count) |index| {
            const offset: i32 = @intCast(index * (circle_size + button_gap));
            self.buttons[index] = .{
                .x = self.panel.x + panel_padding + offset,
                .y = self.panel.y + panel_padding,
                .width = circle_size,
                .height = circle_size + label_gap + label_height,
            };
        }
    }

    fn placeConfirmButtons(self: *Layout) void {
        self.button_count = power_state.confirm_button_count;
        const row_width = power_state.confirm_button_count * confirm_button_width + confirm_button_gap;
        const first_x = self.panel.x + @as(i32, @intCast((self.panel.width - row_width) / 2));
        const row_top = self.question.y + question_height + question_gap;
        for (0..power_state.confirm_button_count) |index| {
            const offset: i32 = @intCast(index * (confirm_button_width + confirm_button_gap));
            self.buttons[index] = .{ .x = first_x + offset, .y = row_top, .width = confirm_button_width, .height = confirm_button_height };
        }
    }

    /// The round part of action button `index`.
    pub fn circleOf(self: Layout, index: usize) Rect {
        const area = self.buttons[index];
        return .{ .x = area.x, .y = area.y, .width = circle_size, .height = circle_size };
    }

    /// The label's row under action button `index`.
    pub fn labelOf(self: Layout, index: usize) Rect {
        const area = self.buttons[index];
        return .{ .x = area.x, .y = area.y + circle_size + label_gap, .width = area.width, .height = label_height };
    }

    /// What the point `x`, `y` is over.
    pub fn hitAt(self: Layout, x: f64, y: f64) Hit {
        if (!paint_kit.rectContains(self.panel, x, y)) return .outside;
        for (0..self.button_count) |index| {
            if (paint_kit.rectContains(self.buttons[index], x, y)) return .{ .button = index };
        }
        return .panel;
    }
};

const testing = std.testing;

test "the panel is centred and the five buttons sit in a row" {
    const layout = Layout.compute(1280, 720, .choose);
    try testing.expectEqual(@as(usize, 5), layout.button_count);
    try testing.expectEqual(@as(i32, 1280 / 2), layout.panel.x + @as(i32, @intCast(layout.panel.width / 2)));
    try testing.expectEqual(@as(i32, 720 / 2), layout.panel.y + @as(i32, @intCast(layout.panel.height / 2)));
    try testing.expectEqual(layout.buttons[0].y, layout.buttons[4].y);
    try testing.expect(layout.buttons[1].x > layout.buttons[0].x + circle_size);
}

test "a point finds its button, the panel or the backdrop" {
    const layout = Layout.compute(1280, 720, .choose);
    const second = layout.buttons[1];
    try testing.expectEqual(Hit{ .button = 1 }, layout.hitAt(@floatFromInt(second.x + 10), @floatFromInt(second.y + 10)));
    try testing.expectEqual(Hit.panel, layout.hitAt(@floatFromInt(layout.panel.x + 2), @floatFromInt(layout.panel.y + 2)));
    try testing.expectEqual(Hit.outside, layout.hitAt(5, 5));
}

test "the confirm step has two buttons inside the same panel" {
    const choose = Layout.compute(1280, 720, .choose);
    const confirm = Layout.compute(1280, 720, .confirm);
    try testing.expectEqual(choose.panel, confirm.panel);
    try testing.expectEqual(@as(usize, 2), confirm.button_count);
    const bottom = confirm.buttons[0].y + @as(i32, @intCast(confirm.buttons[0].height));
    try testing.expect(bottom <= confirm.panel.y + @as(i32, @intCast(confirm.panel.height)));
    try testing.expect(confirm.buttons[1].x > confirm.buttons[0].x);
}

test "a surface smaller than the panel does not overflow" {
    const layout = Layout.compute(100, 50, .choose);
    try testing.expectEqual(@as(i32, 0), layout.panel.x);
}
