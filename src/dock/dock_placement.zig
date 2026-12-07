// SPDX-License-Identifier: GPL-3.0-or-later
//! How the dock's layer surfaces are placed: the dock centred on its edge,
//! the thin trigger strip along the whole edge, and the tooltip and menu
//! surfaces centred on the same edge just past the dock. Plain option
//! values, so they are tested without a compositor.

const std = @import("std");
const layer_surface = @import("../wayland/layer_surface.zig");
const schema = @import("../config/schema.zig");
const dock_layout = @import("dock_layout.zig");

const Options = layer_surface.Options;
const Layout = dock_layout.Layout;
const Size = dock_layout.Size;

/// Compositor rules can match the surfaces by these names.
const dock_namespace = "ryoku-dock";
const trigger_namespace = "ryoku-dock-trigger";
const popup_namespace = "ryoku-dock-popup";
/// Thickness of the strip that brings a hidden dock back.
pub const trigger_thickness = 2;
/// Sits on the very edge, over other surfaces' zones.
const ignore_zones = -1;
/// Keeps clear of other surfaces' zones but reserves none.
const no_zone = 0;

/// The dock surface for `layout`; `reserve` keeps windows clear of it.
pub fn dockOptions(layout: Layout, reserve: bool) Options {
    const size = layout.surfaceSize();
    const zone: i32 = if (reserve) @intCast(layout.thickness()) else no_zone;
    return .{
        .namespace = dock_namespace,
        .width = size.width,
        .height = size.height,
        .exclusive_zone = zone,
        .anchors = edgeAnchor(layout.edge),
        .margins = edgeMargin(layout.edge, dock_layout.edge_margin),
    };
}

/// The trigger strip along the whole of `edge`.
pub fn triggerOptions(edge: schema.DockEdge) Options {
    var anchors = edgeAnchor(edge);
    var options = Options{ .namespace = trigger_namespace, .width = 0, .height = 0, .exclusive_zone = ignore_zones, .anchors = anchors };
    if (edge == .bottom) {
        anchors.left = true;
        anchors.right = true;
        options.height = trigger_thickness;
    } else {
        anchors.top = true;
        anchors.bottom = true;
        options.width = trigger_thickness;
    }
    options.anchors = anchors;
    return options;
}

/// A tooltip or menu surface holding a `box` beside the dock.
pub fn popupOptions(layout: Layout, box: Size, click_through: bool) Options {
    const size = layout.popupSize(box);
    return .{
        .namespace = popup_namespace,
        .width = size.width,
        .height = size.height,
        .exclusive_zone = no_zone,
        .anchors = edgeAnchor(layout.edge),
        .margins = edgeMargin(layout.edge, layout.popupMargin()),
        .click_through = click_through,
    };
}

fn edgeAnchor(edge: schema.DockEdge) layer_surface.Anchors {
    return switch (edge) {
        .bottom => .{ .bottom = true },
        .left => .{ .left = true },
        .right => .{ .right = true },
    };
}

fn edgeMargin(edge: schema.DockEdge, distance: i32) layer_surface.Margins {
    return switch (edge) {
        .bottom => .{ .bottom = distance },
        .left => .{ .left = distance },
        .right => .{ .right = distance },
    };
}

const testing = std.testing;

test "the dock is centred on its edge and reserves its thickness only when asked" {
    const layout = Layout{ .edge = .bottom, .icon_size = 40, .count = 2 };
    const free = dockOptions(layout, false);
    try testing.expect(free.anchors.bottom and !free.anchors.left and !free.anchors.right);
    try testing.expectEqual(@as(i32, no_zone), free.exclusive_zone);
    try testing.expectEqual(@as(i32, dock_layout.edge_margin), free.margins.bottom);
    try testing.expectEqual(@as(i32, 64), dockOptions(layout, true).exclusive_zone);
}

test "the trigger spans the whole edge" {
    const bottom = triggerOptions(.bottom);
    try testing.expect(bottom.anchors.left and bottom.anchors.right and bottom.anchors.bottom);
    try testing.expectEqual(@as(u32, trigger_thickness), bottom.height);
    const left = triggerOptions(.left);
    try testing.expect(left.anchors.top and left.anchors.bottom and left.anchors.left);
    try testing.expectEqual(@as(u32, trigger_thickness), left.width);
}

test "a popup sits just past the dock" {
    const layout = Layout{ .edge = .right, .icon_size = 40, .count = 1 };
    const options = popupOptions(layout, .{ .width = 160, .height = 50 }, true);
    try testing.expect(options.anchors.right and options.click_through);
    try testing.expectEqual(layout.popupMargin(), options.margins.right);
    try testing.expectEqual(@as(u32, 160), options.width);
}
