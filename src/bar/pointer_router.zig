// SPDX-License-Identifier: GPL-3.0-or-later
//! Follows the pointer across the bars, the open popout card and the
//! overlays, and turns its moves, clicks and scrolls into what they ask the
//! shell for: a tag switch, a tray item action, a popout pinned or closed,
//! a card control, or an overlay's input (the overlay set says which).

const std = @import("std");
const pointer = @import("../wayland/pointer.zig");
const item_action = @import("../tray/item_action.zig");
const popout_kind = @import("../popout/popout_kind.zig");
const popout_input = @import("../popout/popout_input.zig");
const pointer_gesture = @import("../overlays/pointer_gesture.zig");
const OverlayInput = @import("../overlays/overlay_input.zig").OverlayInput;
const BarSet = @import("bar_set.zig").BarSet;
const Bar = @import("bar.zig").Bar;

const left_button = pointer_gesture.left_button;
const right_button = pointer_gesture.right_button;
const middle_button = pointer_gesture.middle_button;

/// What a pointer event asks the shell to do.
pub const PointerAction = union(enum) {
    /// Show this Mango tag (1-based).
    switch_tag: u8,
    /// Send an action to the tray item drawn at `index`.
    tray_item: TrayRequest,
    /// Pin or unpin the popout of this trigger.
    popout_trigger: popout_kind.Trigger,
    /// Carry out what the open card asks for.
    popout: popout_input.Action,
    /// The bar's controls button was clicked.
    toggle_controls,
    /// The pointer did something on an overlay; named after the overlay.
    overlay: OverlayInput,

    pub const TrayRequest = struct { index: usize, action: item_action.Action };
};

/// The outcome of one pointer event.
pub const PointerResult = struct {
    action: ?PointerAction = null,
    /// A button went down on a bar away from any popout trigger, which
    /// closes an open popout.
    pressed_bar: bool = false,
};

/// Where the pointer is. Kept by the bar set; changed only here.
pub const PointerState = struct {
    /// The bar or card surface the pointer is over.
    surface: ?pointer.SurfaceId = null,
    x: f64 = 0,
    y: f64 = 0,
    /// True from a left press on the card until its release, for dragging.
    dragging: bool = false,

    /// Lets the pointer go if it was over the destroyed surface `gone`; a
    /// destroyed surface gets no leave event.
    pub fn releaseFrom(self: *PointerState, gone: ?pointer.SurfaceId) void {
        const old = gone orelse return;
        const current = self.surface orelse return;
        if (current == old) self.* = .{};
    }
};

/// Follows `event` and returns what it asks for.
pub fn handle(bars: *BarSet, event: pointer.PointerEvent) PointerResult {
    const state = &bars.pointer;
    switch (event) {
        .enter => |enter| {
            state.surface = enter.surface;
            state.x = enter.position.x;
            state.y = enter.position.y;
            followHover(bars);
            return overlayResult(bars, .hover);
        },
        .leave => |gone| {
            const at: pointer_gesture.PointerAt = .{ .surface = gone, .x = state.x, .y = state.y };
            state.surface = null;
            state.dragging = false;
            followHover(bars);
            return overlayResultAt(bars, at, .leave);
        },
        .motion => |position| {
            state.x = position.x;
            state.y = position.y;
            followHover(bars);
            if (state.dragging) return cardResult(bars, .drag);
            return overlayResult(bars, .hover);
        },
        .button => |button| return buttonResult(bars, button),
        .axis => |axis| return scrollResult(bars, axis),
    }
    return .{};
}

// Tells each bar and the card whether the pointer is over them, so the
// module, row or button under it lights up.
fn followHover(bars: *BarSet) void {
    const surface = bars.pointer.surface;
    const x = bars.pointer.x;
    const y = bars.pointer.y;
    for (bars.bars.items) |*bar| {
        const on_bar = surface != null and surface.? == bar.id();
        const hit = if (on_bar) bar.popoutAt(x) else null;
        bar.pointAt(if (hit) |found| found.kind else null);
    }
    const card = if (bars.popout) |*open| open else return;
    const on_card = surface != null and surface.? == card.id();
    card.pointAt(if (on_card) .{ .x = x, .y = y } else null);
}

/// What the pointer is over, as the popout logic sees it.
pub fn target(bars: *const BarSet) popout_kind.Target {
    const surface = bars.pointer.surface orelse return .none;
    if (bars.popoutUnder(surface) != null) return .card;
    const index = bars.barIndexOf(surface) orelse return .none;
    const hit = bars.bars.items[index].popoutAt(bars.pointer.x) orelse return .none;
    return .{ .trigger = .{ .kind = hit.kind, .bar_index = index, .centre_x = hit.span.centre() } };
}

fn buttonResult(bars: *BarSet, button: pointer.PointerEvent.Button) PointerResult {
    if (!button.pressed) {
        if (button.code == left_button) bars.pointer.dragging = false;
        return overlayResult(bars, .{ .release = button.code });
    }
    const surface = bars.pointer.surface orelse return .{};
    const on_overlay = overlayResult(bars, .{ .press = button.code });
    if (on_overlay.action != null) return on_overlay;
    if (bars.popoutUnder(surface) != null) {
        if (button.code != left_button) return .{};
        bars.pointer.dragging = true;
        return cardResult(bars, .press);
    }
    const index = bars.barIndexOf(surface) orelse return .{};
    return barPress(bars, index, button.code);
}

// What `gesture` where the pointer is means to the overlay under it.
fn overlayResult(bars: *const BarSet, gesture: pointer_gesture.Gesture) PointerResult {
    const surface = bars.pointer.surface orelse return .{};
    return overlayResultAt(bars, .{ .surface = surface, .x = bars.pointer.x, .y = bars.pointer.y }, gesture);
}

fn overlayResultAt(bars: *const BarSet, at: pointer_gesture.PointerAt, gesture: pointer_gesture.Gesture) PointerResult {
    const input = bars.overlays.pointerInput(at, gesture) orelse return .{};
    return .{ .action = .{ .overlay = input } };
}

fn barPress(bars: *const BarSet, index: usize, code: u32) PointerResult {
    if (code == left_button) {
        switch (target(bars)) {
            .trigger => |trigger| return .{ .action = .{ .popout_trigger = trigger } },
            .none, .card => {},
        }
    }
    const bar = &bars.bars.items[index];
    return .{ .action = barAction(bar, bars.pointer.x, code), .pressed_bar = true };
}

// A left click on a tag switches to it, one on the controls button opens or
// closes the control centre; any click on a tray icon goes to its item.
fn barAction(bar: *const Bar, x: f64, code: u32) ?PointerAction {
    if (code == left_button) {
        if (bar.tagAt(x)) |tag_number| return .{ .switch_tag = tag_number };
        if (bar.controlsAt(x)) return .toggle_controls;
    }
    const action: item_action.Action = switch (code) {
        left_button => .activate,
        middle_button => .secondary_activate,
        right_button => .context_menu,
        else => return null,
    };
    const index = bar.trayItemAt(x) orelse return null;
    return .{ .tray_item = .{ .index = index, .action = action } };
}

fn scrollResult(bars: *const BarSet, axis: pointer.PointerEvent.Axis) PointerResult {
    const surface = bars.pointer.surface orelse return .{};
    const on_overlay = overlayResult(bars, .{ .scroll = axis });
    if (on_overlay.action != null) return on_overlay;
    if (bars.popoutUnder(surface) != null) {
        if (axis.orientation != .vertical) return .{};
        return cardResult(bars, .{ .scroll = axis.value });
    }
    const index = bars.barIndexOf(surface) orelse return .{};
    const tray_index = bars.bars.items[index].trayItemAt(bars.pointer.x) orelse return .{};
    const orientation: item_action.Orientation = switch (axis.orientation) {
        .vertical => .vertical,
        .horizontal => .horizontal,
    };
    const scroll: item_action.Action = .{ .scroll = .{ .delta = item_action.scrollSteps(axis.value), .orientation = orientation } };
    return .{ .action = .{ .tray_item = .{ .index = tray_index, .action = scroll } } };
}

fn cardResult(bars: *const BarSet, input: popout_input.Input) PointerResult {
    const surface = bars.pointer.surface orelse return .{};
    const card = bars.popoutUnder(surface) orelse return .{};
    const action = card.actionAt(input, bars.pointer.x, bars.pointer.y) orelse return .{};
    return .{ .action = .{ .popout = action } };
}

const testing = std.testing;

fn emptySet() BarSet {
    return .{ .allocator = testing.allocator, .io = testing.io, .connection = undefined, .font = undefined, .library = undefined };
}

test "a click or scroll away from any bar does nothing" {
    var set = emptySet();
    defer set.deinit();
    const surface: pointer.SurfaceId = @fromBackingInt(@intCast(1));
    const entered = handle(&set, .{ .enter = .{ .surface = surface, .position = .{ .x = 20, .y = 5 } } });
    try testing.expect(entered.action == null);
    try testing.expectEqual(@as(?pointer.SurfaceId, surface), set.pointer.surface);
    const pressed = handle(&set, .{ .button = .{ .pressed = true, .code = left_button } });
    try testing.expect(pressed.action == null and !pressed.pressed_bar);
    try testing.expect(handle(&set, .{ .axis = .{ .orientation = .vertical, .value = 15 } }).action == null);
    try testing.expect(target(&set) == .none);
    _ = handle(&set, .{ .leave = surface });
    try testing.expect(set.pointer.surface == null);
}
