// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws the power menu onto its full-screen surface: a dimmed backdrop, the
//! panel, and either the five round action buttons with their labels or the
//! confirm step's question with Cancel and Confirm. Colours come from the
//! theme; a button the system refuses is drawn dim. The backdrop and the
//! panel's rounded corners are made see-through the same way as the
//! launcher's (`launcher_painter.applyAlpha`).

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const launcher_painter = @import("../launcher/launcher_painter.zig");
const power_layout = @import("power_layout.zig");
const power_state = @import("power_state.zig");

const Layout = power_layout.Layout;
const Rect = shapes.Rect;
const Action = power_state.Action;

/// Corner radius of the panel and of the confirm step's wide buttons.
const panel_radius = 20;
const confirm_button_radius = 16;
const cancel_text = "Cancel";
const confirm_text = "Confirm";
const question_mark = "?";

/// Everything the menu shows.
pub const View = struct {
    mode: power_state.Mode,
    selected: usize,
    /// The action being confirmed, in the confirm step.
    pending: Action,
    availability: power_state.Availability,
};

/// Draws `view` placed by `layout`, alpha included.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: View) !void {
    const palette = kit.palette;
    const backdrop = launcher_painter.backdrop_alpha;
    canvas.fill(launcher_painter.premultiplied(palette.scrim, backdrop));
    shapes.fillRoundedRect(canvas, layout.panel, panel_radius, palette.surface_container);
    switch (view.mode) {
        .choose => try drawActions(kit, canvas, layout, view),
        .confirm => try drawConfirm(kit, canvas, layout, view),
    }
    launcher_painter.applyAlpha(canvas, layout.panel, panel_radius, backdrop);
}

fn drawActions(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: View) !void {
    for (0..layout.button_count) |index| {
        const action: Action = @fromBackingInt(@intCast(index));
        const allowed = view.availability.allows(action);
        try drawActionButton(kit, canvas, layout, action, index == view.selected, allowed);
    }
}

// A circle with the icon, and the label under it. The selected button is
// filled with the accent; a refused one is dimmed.
fn drawActionButton(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, action: Action, selected: bool, allowed: bool) !void {
    const palette = kit.palette;
    const index = @backingInt(action);
    const circle = layout.circleOf(index);
    const fill = if (selected and allowed) palette.primary else if (selected) palette.surface_container_highest else palette.surface_container_high;
    const ink = if (!allowed) palette.outline else if (selected) palette.on_primary else palette.on_surface;
    shapes.fillCircle(canvas, circle, fill);
    try drawCentredIcon(kit, canvas, circle, action, ink);
    const label = layout.labelOf(index);
    const label_ink = if (!allowed) palette.outline else if (selected) palette.primary else palette.on_surface_variant;
    try drawCentredText(kit, canvas, label, action.label(), label_ink);
}

// The icon, or the label's first letter when there is no icon font.
fn drawCentredIcon(kit: paint_kit.Kit, canvas: Canvas, circle: Rect, action: Action, ink: theme.Rgb) !void {
    const icons = kit.icons orelse {
        var letter_buffer: [4]u8 = undefined;
        const letter = launcher_painter.firstLetter(action.label(), &letter_buffer);
        return drawCentredText(kit, canvas, circle, letter, ink);
    };
    const name = action.iconName();
    const width: i32 = @intCast(try icons.width(name));
    const x = circle.x + @divTrunc(@as(i32, @intCast(circle.width)) - width, 2);
    _ = try paint_kit.Kit.drawIcon(canvas, icons, x, circle.y, circle.height, name, ink);
}

fn drawCentredText(kit: paint_kit.Kit, canvas: Canvas, area: Rect, text: []const u8, ink: theme.Rgb) !void {
    const width: i32 = @intCast(try kit.font.measure(text));
    const x = area.x + @divTrunc(@as(i32, @intCast(area.width)) - width, 2);
    try kit.drawText(canvas, x, area.y, area.height, text, ink);
}

// "<Action>?" above Cancel and Confirm; the selected button is filled.
fn drawConfirm(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: View) !void {
    const palette = kit.palette;
    var question_buffer: [32]u8 = undefined;
    const question = try std.fmt.bufPrint(&question_buffer, "{s}{s}", .{ view.pending.label(), question_mark });
    try drawCentredText(kit, canvas, layout.question, question, palette.on_surface);
    const captions = [power_state.confirm_button_count][]const u8{ cancel_text, confirm_text };
    for (captions, 0..) |caption, index| {
        const area = layout.buttons[index];
        const selected = index == view.selected;
        const fill = if (selected) palette.primary else palette.surface_container_high;
        const ink = if (selected) palette.on_primary else palette.on_surface;
        shapes.fillRoundedRect(canvas, area, confirm_button_radius, fill);
        try drawCentredText(kit, canvas, area, caption, ink);
    }
}
