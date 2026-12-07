// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the control centre's sections sit on the panel, and the order the
//! keyboard focus walks through their controls. Sections stack top to bottom
//! in the configured order; one whose height is 0 right now (such as media
//! with no player) takes no room, and one that does not fit is left off.
//! Pure geometry: no drawing, no Wayland.

const std = @import("std");
const schema = @import("../config/schema.zig");
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");

const Rect = shapes.Rect;
pub const Section = schema.ControlsSection;

/// How many kinds of section there are.
pub const section_count = @typeInfo(Section).@"enum".field_names.len;

/// Space between the panel's edge and the sections.
pub const panel_padding = 16;
/// Space between two sections.
pub const section_gap = 12;

/// A height per section; 0 hides it for now.
pub const Heights = std.EnumArray(Section, u32);
/// How many focusable controls each section has right now.
pub const FocusCounts = std.EnumArray(Section, u8);

/// One section and the area it was given.
pub const Placed = struct { section: Section, area: Rect };

/// The sections placed on one panel.
pub const Layout = struct {
    placed: [section_count]Placed = undefined,
    len: usize = 0,

    /// Stacks the sections of `order` on a `width` x `height` panel.
    pub fn compute(width: u32, height: u32, order: []const Section, heights: Heights) Layout {
        var layout = Layout{};
        const inner_width = width -| 2 * panel_padding;
        const bottom: i64 = @as(i64, height) - panel_padding;
        var top: i64 = panel_padding;
        for (order) |section| {
            const section_height = heights.get(section);
            if (section_height == 0) continue;
            if (top + section_height > bottom) break;
            layout.placed[layout.len] = .{
                .section = section,
                .area = .{ .x = panel_padding, .y = @intCast(top), .width = inner_width, .height = section_height },
            };
            layout.len += 1;
            top += section_height + section_gap;
        }
        return layout;
    }

    /// The placed sections, top to bottom.
    pub fn slice(self: *const Layout) []const Placed {
        return self.placed[0..self.len];
    }

    /// The area of `section`, or null when it is not on the panel.
    pub fn areaOf(self: *const Layout, section: Section) ?Rect {
        for (self.slice()) |placed| {
            if (placed.section == section) return placed.area;
        }
        return null;
    }

    /// The section under the point `x`, `y`, or null for the gaps.
    pub fn sectionAt(self: *const Layout, x: f64, y: f64) ?Placed {
        for (self.slice()) |placed| {
            if (paint_kit.rectContains(placed.area, x, y)) return placed;
        }
        return null;
    }
};

/// One focusable control: the section it is in and its number there.
pub const FocusTarget = struct { section: Section, index: u8 };

/// Moves the keyboard focus one control forward (Tab) or back (Shift+Tab)
/// through the sections of `layout`, wrapping at both ends. From no focus,
/// forward starts at the first control and back at the last. Null when
/// nothing on the panel takes the focus.
pub fn stepFocus(current: ?FocusTarget, layout: *const Layout, counts: FocusCounts, forward: bool) ?FocusTarget {
    var targets: [section_count * std.math.maxInt(u8)]FocusTarget = undefined;
    const all = listTargets(layout, counts, &targets);
    if (all.len == 0) return null;
    const position = positionOf(current, all) orelse return if (forward) all[0] else all[all.len - 1];
    if (forward) return all[(position + 1) % all.len];
    return all[(position + all.len - 1) % all.len];
}

/// `current` when it still names a control on the panel, else null; for
/// after a section was hidden or lost controls.
pub fn keepFocus(current: ?FocusTarget, layout: *const Layout, counts: FocusCounts) ?FocusTarget {
    const target = current orelse return null;
    if (layout.areaOf(target.section) == null) return null;
    if (target.index >= counts.get(target.section)) return null;
    return target;
}

// Every focusable control of the placed sections, in focus order.
fn listTargets(layout: *const Layout, counts: FocusCounts, buffer: []FocusTarget) []const FocusTarget {
    var len: usize = 0;
    for (layout.slice()) |placed| {
        for (0..counts.get(placed.section)) |index| {
            buffer[len] = .{ .section = placed.section, .index = @intCast(index) };
            len += 1;
        }
    }
    return buffer[0..len];
}

fn positionOf(current: ?FocusTarget, all: []const FocusTarget) ?usize {
    const target = current orelse return null;
    for (all, 0..) |candidate, position| {
        if (std.meta.eql(candidate, target)) return position;
    }
    return null;
}

const testing = std.testing;

fn testHeights() Heights {
    var heights = Heights.initFill(40);
    heights.set(.media, 0);
    return heights;
}

test "sections stack in the configured order and a hidden one takes no room" {
    const order = [_]Section{ .levels, .media, .header };
    const layout = Layout.compute(380, 700, &order, testHeights());
    try testing.expectEqual(@as(usize, 2), layout.len);
    try testing.expectEqual(Section.levels, layout.placed[0].section);
    try testing.expectEqual(@as(i32, panel_padding), layout.placed[0].area.y);
    try testing.expectEqual(@as(i32, panel_padding + 40 + section_gap), layout.areaOf(.header).?.y);
    try testing.expect(layout.areaOf(.media) == null);
    try testing.expectEqual(@as(u32, 380 - 2 * panel_padding), layout.placed[0].area.width);
}

test "a section that does not fit is left off" {
    const order = [_]Section{ .header, .toggles, .levels };
    const layout = Layout.compute(380, 2 * panel_padding + 40 + section_gap + 39, &order, testHeights());
    try testing.expectEqual(@as(usize, 1), layout.len);
}

test "a point finds its section, the gap finds none" {
    const order = [_]Section{ .header, .toggles };
    const layout = Layout.compute(380, 700, &order, testHeights());
    try testing.expectEqual(Section.toggles, layout.sectionAt(30, panel_padding + 40 + section_gap + 5).?.section);
    try testing.expect(layout.sectionAt(30, panel_padding + 40 + 2) == null);
}

test "the focus walks every control in order and wraps both ways" {
    const order = [_]Section{ .header, .levels, .toggles };
    const layout = Layout.compute(380, 700, &order, testHeights());
    var counts = FocusCounts.initFill(0);
    counts.set(.header, 2);
    counts.set(.toggles, 1);
    var focus = stepFocus(null, &layout, counts, true);
    try testing.expectEqual(FocusTarget{ .section = .header, .index = 0 }, focus.?);
    focus = stepFocus(focus, &layout, counts, true);
    try testing.expectEqual(FocusTarget{ .section = .header, .index = 1 }, focus.?);
    focus = stepFocus(focus, &layout, counts, true);
    try testing.expectEqual(FocusTarget{ .section = .toggles, .index = 0 }, focus.?);
    focus = stepFocus(focus, &layout, counts, true);
    try testing.expectEqual(FocusTarget{ .section = .header, .index = 0 }, focus.?);
    focus = stepFocus(focus, &layout, counts, false);
    try testing.expectEqual(FocusTarget{ .section = .toggles, .index = 0 }, focus.?);
    try testing.expectEqual(FocusTarget{ .section = .toggles, .index = 0 }, stepFocus(null, &layout, counts, false).?);
}

test "nothing focusable means no focus, and a vanished control loses it" {
    const order = [_]Section{.header};
    const layout = Layout.compute(380, 700, &order, testHeights());
    try testing.expect(stepFocus(null, &layout, FocusCounts.initFill(0), true) == null);
    const gone = FocusTarget{ .section = .header, .index = 1 };
    var counts = FocusCounts.initFill(0);
    counts.set(.header, 1);
    try testing.expect(keepFocus(gone, &layout, counts) == null);
    const kept = FocusTarget{ .section = .header, .index = 0 };
    try testing.expectEqual(kept, keepFocus(kept, &layout, counts).?);
    try testing.expect(keepFocus(.{ .section = .levels, .index = 0 }, &layout, counts) == null);
}
