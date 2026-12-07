// SPDX-License-Identifier: GPL-3.0-or-later
//! What the user is choosing on the frozen screen: a dragged region, a
//! whole output or a window. Positions are surface (logical) pixels of one
//! output. Pure, so every rule is tested without a compositor.

const std = @import("std");
const area = @import("area.zig");

const Rect = area.Rect;
const Point = area.Point;
const Size = area.Size;

/// Most outputs one screenshot covers; more than any desk has.
pub const max_outputs = 16;
/// Most windows offered in window mode.
pub const max_windows = 64;

/// How the user picks what to save.
pub const Mode = enum {
    region,
    output,
    window,

    /// The name shown in the hint.
    pub fn label(self: Mode) []const u8 {
        return switch (self) {
            .region => "Region",
            .output => "Output",
            .window => "Window",
        };
    }
};

/// A rectangle on one output.
pub const Target = struct {
    output: usize,
    rect: Rect,
};

/// The selection's state. Make with `init`.
pub const Selection = struct {
    mode: Mode,
    sizes: [max_outputs]Size = @splat(.{ .width = 0, .height = 0 }),
    output_count: usize,
    /// Windows, topmost first, in their output's surface pixels.
    windows: [max_windows]Target = undefined,
    window_count: usize = 0,
    /// What output or window mode would pick now.
    hover: ?Target = null,
    /// The drag's first corner while a region is dragged.
    drag_start: ?Target = null,
    /// The region dragged so far, or the one confirmed.
    region: ?Target = null,
    /// True once a region drag ended on a region with a size.
    confirmed: bool = false,

    /// A selection over outputs of `sizes`, starting in `mode`.
    pub fn init(mode: Mode, sizes: []const Size) Selection {
        var selection = Selection{ .mode = mode, .output_count = @min(sizes.len, max_outputs) };
        @memcpy(selection.sizes[0..selection.output_count], sizes[0..selection.output_count]);
        return selection;
    }

    /// Offers `target` in window mode. Ignored when the list is full or
    /// the window is not on a known output.
    pub fn addWindow(self: *Selection, target: Target) void {
        if (self.window_count == max_windows or target.output >= self.output_count) return;
        const rect = area.clampTo(target.rect, self.sizes[target.output]);
        if (area.isEmpty(rect)) return;
        self.windows[self.window_count] = .{ .output = target.output, .rect = rect };
        self.window_count += 1;
    }

    /// True when window mode has windows to offer.
    pub fn hasWindows(self: *const Selection) bool {
        return self.window_count > 0;
    }

    /// Switches to the next mode (window only when there are windows) and
    /// forgets what was chosen.
    pub fn cycleMode(self: *Selection) void {
        self.mode = switch (self.mode) {
            .region => .output,
            .output => if (self.hasWindows()) .window else .region,
            .window => .region,
        };
        self.reset();
    }

    /// Forgets the region, the drag and the hover.
    pub fn reset(self: *Selection) void {
        self.hover = null;
        self.drag_start = null;
        self.region = null;
        self.confirmed = false;
    }

    /// The pointer moved to `x`, `y` on `output`. True when what is shown changed.
    pub fn motion(self: *Selection, output: usize, x: f64, y: f64) bool {
        if (output >= self.output_count) return false;
        if (self.drag_start) |start| {
            if (start.output != output) return false;
            const corner = area.pixelAt(x, y, self.sizes[output]);
            self.region = .{ .output = output, .rect = area.fromCorners(.{ .x = start.rect.x, .y = start.rect.y }, corner) };
            return true;
        }
        const hover = self.targetAt(output, x, y);
        if (std.meta.eql(hover, self.hover)) return false;
        self.hover = hover;
        return true;
    }

    /// The left button went down at `x`, `y` on `output`. Returns the
    /// target to save at once (output and window modes), else null.
    pub fn press(self: *Selection, output: usize, x: f64, y: f64) ?Target {
        if (output >= self.output_count) return null;
        if (self.mode != .region) {
            self.hover = self.targetAt(output, x, y);
            return self.hover;
        }
        const corner = area.pixelAt(x, y, self.sizes[output]);
        self.reset();
        self.drag_start = .{ .output = output, .rect = .{ .x = corner.x, .y = corner.y, .width = 0, .height = 0 } };
        self.region = .{ .output = output, .rect = self.drag_start.?.rect };
        return null;
    }

    /// The left button came up. A drag that covered pixels confirms its
    /// region. True when what is shown changed.
    pub fn release(self: *Selection) bool {
        if (self.drag_start == null) return false;
        self.drag_start = null;
        const region = self.region orelse return true;
        if (area.isEmpty(region.rect)) {
            self.region = null;
        } else {
            self.confirmed = true;
        }
        return true;
    }

    /// Moves the confirmed region by `dx`, `dy`, or grows it at its right
    /// and bottom edges when `resize`. Kept on its output and at least a
    /// pixel in size. True when it changed.
    pub fn nudge(self: *Selection, dx: i32, dy: i32, resize: bool) bool {
        if (!self.confirmed) return false;
        const region = &self.region.?;
        const size = self.sizes[region.output];
        const old = region.rect;
        var rect = old;
        if (resize) {
            rect.width = @intCast(std.math.clamp(@as(i64, rect.width) + dx, 1, @as(i64, size.width) - rect.x));
            rect.height = @intCast(std.math.clamp(@as(i64, rect.height) + dy, 1, @as(i64, size.height) - rect.y));
        } else {
            rect.x = @intCast(std.math.clamp(@as(i64, rect.x) + dx, 0, @as(i64, size.width) - rect.width));
            rect.y = @intCast(std.math.clamp(@as(i64, rect.y) + dy, 0, @as(i64, size.height) - rect.height));
        }
        region.rect = rect;
        return !std.meta.eql(old, rect);
    }

    /// What output or window mode offers at `x`, `y` on `output`.
    pub fn targetAt(self: *const Selection, output: usize, x: f64, y: f64) ?Target {
        return switch (self.mode) {
            .region => null,
            .output => .{ .output = output, .rect = .{ .x = 0, .y = 0, .width = self.sizes[output].width, .height = self.sizes[output].height } },
            .window => self.windowAt(output, x, y),
        };
    }

    fn windowAt(self: *const Selection, output: usize, x: f64, y: f64) ?Target {
        for (self.windows[0..self.window_count]) |window| {
            if (window.output == output and area.contains(window.rect, x, y)) return window;
        }
        return null;
    }

    /// The rectangle shown clear (undimmed) on `output`, if any.
    pub fn clearOn(self: *const Selection, output: usize) ?Rect {
        const shown = self.region orelse self.hover orelse return null;
        if (shown.output != output) return null;
        return shown.rect;
    }
};

const testing = std.testing;
const two_outputs = [_]Size{ .{ .width = 1280, .height = 720 }, .{ .width = 800, .height = 600 } };

test "a region drag confirms its rectangle on release" {
    var selection = Selection.init(.region, &two_outputs);
    try testing.expectEqual(@as(?Target, null), selection.press(0, 600, 300));
    try testing.expect(selection.motion(0, 650, 350));
    try testing.expect(selection.motion(0, 700.4, 400.9));
    try testing.expect(selection.release());
    try testing.expect(selection.confirmed);
    try testing.expectEqual(Rect{ .x = 600, .y = 300, .width = 100, .height = 100 }, selection.region.?.rect);
    try testing.expectEqual(@as(?Rect, null), selection.clearOn(1));
}

test "a click without a drag selects nothing" {
    var selection = Selection.init(.region, &two_outputs);
    _ = selection.press(0, 10, 10);
    _ = selection.release();
    try testing.expect(!selection.confirmed and selection.region == null);
}

test "arrows move and Shift+arrows resize, kept on the output" {
    var selection = Selection.init(.region, &two_outputs);
    _ = selection.press(1, 0, 0);
    _ = selection.motion(1, 100, 50);
    _ = selection.release();
    try testing.expect(!selection.nudge(-1, 0, false));
    try testing.expect(selection.nudge(5, 2, false));
    try testing.expectEqual(Rect{ .x = 5, .y = 2, .width = 100, .height = 50 }, selection.region.?.rect);
    try testing.expect(selection.nudge(-200, 1, true));
    try testing.expectEqual(Rect{ .x = 5, .y = 2, .width = 1, .height = 51 }, selection.region.?.rect);
}

test "output mode picks the output under the pointer" {
    var selection = Selection.init(.output, &two_outputs);
    try testing.expect(selection.motion(1, 5, 5));
    try testing.expect(!selection.motion(1, 6, 6));
    const picked = selection.press(1, 5, 5).?;
    try testing.expectEqual(@as(usize, 1), picked.output);
    try testing.expectEqual(@as(u32, 800), picked.rect.width);
}

test "window mode picks the topmost window and is skipped without windows" {
    var selection = Selection.init(.region, &two_outputs);
    selection.cycleMode();
    selection.cycleMode();
    try testing.expectEqual(Mode.region, selection.mode);
    selection.addWindow(.{ .output = 0, .rect = .{ .x = 100, .y = 100, .width = 200, .height = 150 } });
    selection.addWindow(.{ .output = 0, .rect = .{ .x = 0, .y = 0, .width = 640, .height = 720 } });
    selection.addWindow(.{ .output = 5, .rect = .{ .x = 0, .y = 0, .width = 10, .height = 10 } });
    try testing.expectEqual(@as(usize, 2), selection.window_count);
    selection.cycleMode();
    selection.cycleMode();
    try testing.expectEqual(Mode.window, selection.mode);
    try testing.expectEqual(@as(u32, 200), selection.press(0, 150, 150).?.rect.width);
    try testing.expectEqual(@as(u32, 640), selection.press(0, 50, 50).?.rect.width);
    try testing.expectEqual(@as(?Target, null), selection.press(0, 900, 50));
}
