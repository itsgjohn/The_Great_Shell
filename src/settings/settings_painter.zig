// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws the settings window onto its surface: a dimmed backdrop, the
//! window, the section list (sections that are off are dimmed and carry a
//! quick switch), the page title, the page's rows (`settings_row_painter`)
//! and the status line. Only rows wholly inside their area are drawn, which
//! is how scrolling clips. Colours come from the theme.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const toggle_button = @import("../popout/widgets/toggle_button.zig");
const launcher_painter = @import("../launcher/launcher_painter.zig");
const schema = @import("../config/schema.zig");
const catalog = @import("catalog.zig");
const settings_layout = @import("settings_layout.zig");
const settings_window = @import("settings_window.zig");
const settings_writes = @import("settings_writes.zig");
const row_painter = @import("settings_row_painter.zig");

const Layout = settings_layout.Layout;
const Rect = shapes.Rect;
const View = settings_window.View;

/// Corner radius of the window, of a selected section and of the status pill.
const window_radius = 20;
const selection_radius = 10;
const status_radius = 8;
/// Space between a section's edge and its label.
const label_inset = 12;
/// What the status line says when there is nothing else to say.
const hint_text = "Tab moves  Enter changes  Left/Right steps  Delete resets  Esc closes";

/// Draws `view` placed by `layout`, alpha included.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: *const View) !void {
    const palette = kit.palette;
    const backdrop = launcher_painter.backdrop_alpha;
    canvas.fill(launcher_painter.premultiplied(palette.scrim, backdrop));
    shapes.fillRoundedRect(canvas, layout.window, window_radius, palette.surface_container);
    try drawSections(kit, canvas, layout, view);
    const section = &catalog.sections[view.section];
    try kit.drawText(canvas, layout.title.x, layout.title.y, layout.title.height, section.label, palette.on_surface);
    try drawRows(kit, canvas, layout, view);
    try drawStatus(kit, canvas, layout.status, view);
    launcher_painter.applyAlpha(canvas, layout.window, window_radius, backdrop);
}

fn drawSections(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: *const View) !void {
    const palette = kit.palette;
    for (catalog.sections, 0..) |section, index| {
        const row = layout.sectionRow(index);
        if (!Layout.shows(layout.sidebar, row)) continue;
        const selected = index == view.section;
        const focused = selected and view.pane == .sections and view.edit == null;
        const hovered = isHovered(view, .{ .section = index }) or isHovered(view, .{ .section_switch = index });
        const fill = if (focused) palette.secondary_container else if (selected) palette.surface_container_highest else palette.surface_container;
        const lit: f32 = if (hovered) 1 else 0;
        shapes.fillRoundedRect(canvas, row, selection_radius, paint_kit.lifted(fill, palette.on_surface, lit));
        const on = sectionIsOn(view, section.name);
        const ink = if (on == false) palette.outline else if (focused) palette.on_secondary_container else palette.on_surface;
        try kit.drawText(canvas, row.x + label_inset, row.y, row.height, section.label, ink);
        if (on) |is_on| {
            const knob = Layout.sectionSwitch(row);
            toggle_button.draw(canvas, palette, knob.x, knob.y, is_on);
        }
    }
}

// Null for sections without an `enabled` key.
fn sectionIsOn(view: *const View, section_name: []const u8) ?bool {
    _ = catalog.find(section_name, "enabled") orelse return null;
    const text = settings_writes.textOf(view.config, section_name, "enabled");
    return std.mem.eql(u8, text.slice(), "true");
}

fn drawRows(kit: paint_kit.Kit, canvas: Canvas, layout: Layout, view: *const View) !void {
    const stops = view.stops.slice();
    for (stops, 0..) |_, index| {
        const rect = layout.row(stops, index);
        if (!Layout.shows(layout.pane, rect)) continue;
        try row_painter.drawRow(kit, canvas, rect, view, index);
    }
}

// The refusal on a pill in the error colours, else the key hint.
fn drawStatus(kit: paint_kit.Kit, canvas: Canvas, area: Rect, view: *const View) !void {
    const palette = kit.palette;
    const message = view.message.slice();
    if (message.len == 0) {
        return kit.drawText(canvas, area.x, area.y, area.height, hint_text, palette.on_surface_variant);
    }
    shapes.fillRoundedRect(canvas, area, status_radius, palette.error_container);
    try kit.drawText(canvas, area.x + label_inset, area.y, area.height, message, palette.on_error_container);
}

/// True when the pointer is over `hit`.
pub fn isHovered(view: *const View, hit: settings_layout.Hit) bool {
    const hover = view.hover orelse return false;
    return std.meta.eql(hover, hit);
}

test "a section without an enabled key has no switch" {
    var config = schema.Config{};
    config.launcher.enabled = true;
    const view = View{
        .config = &config,
        .section = 0,
        .pane = .sections,
        .focus = 0,
        .stops = .{},
        .scroll = .{},
        .hover = null,
        .edit = null,
        .add_pick = 0,
        .message = .{},
    };
    try std.testing.expectEqual(@as(?bool, null), sectionIsOn(&view, "clock"));
    try std.testing.expectEqual(@as(?bool, true), sectionIsOn(&view, "launcher"));
    try std.testing.expectEqual(@as(?bool, false), sectionIsOn(&view, "osd"));
}
