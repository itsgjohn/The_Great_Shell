// SPDX-License-Identifier: GPL-3.0-or-later
//! What the control centre shows and how each section answers the three
//! questions the panel asks of it: how tall it is now, how many controls
//! take the focus, and which control lies under the pointer; plus drawing
//! it. Every section kind is handled here by name, so adding what a section
//! shows means one file in `sections/` and one line per question here.

const std = @import("std");
const schema = @import("../../config/schema.zig");
const Canvas = @import("../../draw/canvas.zig").Canvas;
const paint_kit = @import("../../popout/widgets/paint_kit.zig");
const section_layout = @import("../section_layout.zig");
const panel_data = @import("../panel_data.zig");
const header_section = @import("header_section.zig");
const toggles_section = @import("toggles_section.zig");
const levels_section = @import("levels_section.zig");
const connections_section = @import("connections_section.zig");
const media_section = @import("media_section.zig");
const notifications_section = @import("notifications_section.zig");
const pointed = @import("pointed.zig");

const Section = section_layout.Section;
const Placed = section_layout.Placed;
pub const FocusTarget = section_layout.FocusTarget;
pub const Expanded = pointed.Expanded;
pub const Activation = pointed.Activation;

/// Everything the panel shows.
pub const View = struct {
    /// The sections, top to bottom.
    sections: schema.SectionList = .{},
    toggles: schema.ToggleList = .{},
    edge: schema.ControlsEdge = .right,
    /// Panel width in pixels.
    width: u32 = 0,
    header: header_section.Content = .{},
    /// What the readers know, for the other sections.
    data: panel_data.Data = .{},
    /// The connections list that is folded open, if any.
    expanded: ?Expanded = null,
    /// The control with the keyboard focus, if any.
    focus: ?FocusTarget = null,
    /// The control under the pointer, if any.
    hover: ?FocusTarget = null,
};

/// A control under the pointer.
pub const Control = struct {
    target: FocusTarget,
    /// For a slider, the value the pointer's column stands for.
    percent: ?u8 = null,
};

/// What a pointer position is over.
pub const Hit = union(enum) {
    /// Off the panel: a click closes it.
    outside,
    /// The panel but no control.
    panel,
    /// A control.
    control: Control,
};

/// How tall each section is for `view`; 0 hides it for now.
pub fn heights(view: *const View) section_layout.Heights {
    var result = section_layout.Heights.initFill(0);
    for (std.enums.values(Section)) |section| result.set(section, heightOf(section, view));
    return result;
}

fn heightOf(section: Section, view: *const View) u32 {
    return switch (section) {
        .header => header_section.height,
        .toggles => toggles_section.height(&view.toggles, &view.data),
        .levels => levels_section.height(&view.data),
        .connections => connections_section.height(&view.data, view.expanded),
        .media => media_section.height(&view.data.music),
        .notifications => notifications_section.height(&view.data.notifications),
    };
}

/// How many controls of each section take the focus for `view`.
pub fn focusCounts(view: *const View) section_layout.FocusCounts {
    var result = section_layout.FocusCounts.initFill(0);
    result.set(.header, view.header.focusCount());
    result.set(.toggles, toggles_section.focusCount(&view.toggles, &view.data));
    result.set(.levels, levels_section.focusCount(&view.data));
    result.set(.connections, connections_section.focusCount(&view.data, view.expanded));
    result.set(.media, media_section.focusCount(&view.data.music));
    result.set(.notifications, notifications_section.focusCount(&view.data.notifications));
    return result;
}

/// The sections of `view` placed on a `width` x `height` panel.
pub fn layoutFor(view: *const View, width: u32, height: u32) section_layout.Layout {
    return section_layout.Layout.compute(width, height, view.sections.slice(), heights(view));
}

/// What the point `x`, `y` on the panel is over.
pub fn hitAt(layout: *const section_layout.Layout, view: *const View, x: f64, y: f64) Hit {
    const placed = layout.sectionAt(x, y) orelse return .panel;
    const found = controlAt(placed, view, x, y) orelse return .panel;
    return .{ .control = .{ .target = .{ .section = placed.section, .index = found.index }, .percent = found.percent } };
}

fn controlAt(placed: Placed, view: *const View, x: f64, y: f64) ?pointed.Pointed {
    const area = placed.area;
    const data = &view.data;
    return switch (placed.section) {
        .header => if (header_section.buttonAt(area, &view.header, x, y)) |index| .{ .index = index } else null,
        .toggles => toggles_section.controlAt(area, &view.toggles, data, x, y),
        .levels => levels_section.controlAt(area, data, x, y),
        .connections => connections_section.controlAt(area, data, view.expanded, x, y),
        .media => media_section.controlAt(area, &data.music, x, y),
        .notifications => notifications_section.controlAt(area, &data.notifications, x, y),
    };
}

/// What using the control `target` leads to; `percent` is the slider value
/// of a click. The header's buttons are answered by the caller.
pub fn activate(view: *const View, target: FocusTarget, percent: ?u8) Activation {
    const data = &view.data;
    return switch (target.section) {
        .header => .none,
        .toggles => toggles_section.activate(&view.toggles, data, target.index),
        .levels => levels_section.activate(data, target.index, percent),
        .connections => connections_section.activate(data, view.expanded, target.index),
        .media => media_section.activate(&data.music, target.index),
        .notifications => notifications_section.activate(&data.notifications, target.index),
    };
}

/// What stepping the control `target` up or down (an arrow key) leads to;
/// null for a control that is not a slider.
pub fn step(view: *const View, target: FocusTarget, forward: bool) ?Activation {
    if (target.section != .levels) return null;
    return levels_section.step(&view.data, target.index, forward);
}

/// Draws one placed section of `view`.
pub fn draw(kit: paint_kit.Kit, canvas: Canvas, placed: Placed, view: *const View) !void {
    const focused = indexIn(view.focus, placed.section);
    const hovered = indexIn(view.hover, placed.section);
    const area = placed.area;
    const data = &view.data;
    switch (placed.section) {
        .header => try header_section.draw(kit, canvas, area, &view.header, focused, hovered),
        .toggles => try toggles_section.draw(kit, canvas, area, &view.toggles, data, focused, hovered),
        .levels => try levels_section.draw(kit, canvas, area, data, focused, hovered),
        .connections => try connections_section.draw(kit, canvas, area, data, view.expanded, focused, hovered),
        .media => try media_section.draw(kit, canvas, area, &data.music, focused, hovered),
        .notifications => try notifications_section.draw(kit, canvas, area, &data.notifications, focused, hovered),
    }
}

// The control number of `target` when it is in `section`.
fn indexIn(target: ?FocusTarget, section: Section) ?u8 {
    const known = target orelse return null;
    if (known.section != section) return null;
    return known.index;
}

const testing = std.testing;

test "the header button under the pointer is a control hit" {
    const view = View{ .sections = schema.SectionList.of(&.{ .toggles, .header }), .header = .{ .power = true } };
    const layout = layoutFor(&view, 380, 700);
    const header = layout.areaOf(.header).?;
    const button = header_section.buttonArea(header, 1, 0);
    const hit = hitAt(&layout, &view, @floatFromInt(button.x + 4), @floatFromInt(button.y + 4));
    try testing.expectEqual(Hit{ .control = .{ .target = .{ .section = .header, .index = 0 } } }, hit);
    try testing.expectEqual(Hit.panel, hitAt(&layout, &view, 1, 1));
}

test "focus counts follow the header's buttons" {
    const view = View{ .header = .{ .settings = true, .power = true } };
    try testing.expectEqual(@as(u8, 2), focusCounts(&view).get(.header));
    try testing.expectEqual(@as(u8, 0), focusCounts(&view).get(.levels));
}

test "each section's controls are counted once the data has them" {
    var view = View{ .toggles = schema.ToggleList.of(&.{ .wifi, .dnd }) };
    view.data.brightness = 40;
    view.data.music.available = true;
    const counts = focusCounts(&view);
    try testing.expectEqual(@as(u8, 2), counts.get(.toggles));
    try testing.expectEqual(@as(u8, 1), counts.get(.levels));
    try testing.expectEqual(@as(u8, 2), counts.get(.connections));
    try testing.expectEqual(@as(u8, 3), counts.get(.media));
    try testing.expectEqual(@as(u8, 0), counts.get(.notifications));
}

test "a section without data has no height and a missing player hides media" {
    const view = View{};
    const result = heights(&view);
    try testing.expectEqual(@as(u32, 0), result.get(.media));
    try testing.expectEqual(@as(u32, 0), result.get(.levels));
    try testing.expect(result.get(.connections) > 0);
}
