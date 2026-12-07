// SPDX-License-Identifier: GPL-3.0-or-later
//! The small toolbar under a selected region: where its buttons go and
//! which one the pointer is on. Drawing is `overlay_painter.zig`'s job.

const std = @import("std");
const area = @import("area.zig");
const Tool = @import("annotations.zig").Tool;

const Rect = area.Rect;

/// The toolbar's buttons, left to right.
pub const Button = enum {
    rect,
    arrow,
    pen,
    redact,
    undo,
    save,
    cancel,

    /// The text on the button.
    pub fn label(self: Button) []const u8 {
        return switch (self) {
            .rect => "Rect",
            .arrow => "Arrow",
            .pen => "Pen",
            .redact => "Redact",
            .undo => "Undo",
            .save => "Save",
            .cancel => "Cancel",
        };
    }

    /// The drawing tool the button picks, or null for the other buttons.
    pub fn tool(self: Button) ?Tool {
        return switch (self) {
            .rect => .rect,
            .arrow => .arrow,
            .pen => .pen,
            .redact => .redact,
            .undo, .save, .cancel => null,
        };
    }
};

const button_count = @typeInfo(Button).@"enum".field_names.len;
/// Size of one button; wide enough for the longest label at the UI font.
pub const button_width = 64;
pub const button_height = 28;
/// Space around and between the buttons.
pub const padding = 4;
/// Space between the region and the toolbar.
const gap = 8;
/// Width and height of the whole toolbar.
pub const width: i32 = button_count * button_width + (button_count + 1) * padding;
pub const height: i32 = button_height + 2 * padding;

/// Where the toolbar sits for the region `region` on an output of `size`:
/// under the region when it fits, else above it, else inside its bottom
/// edge; always kept on the output.
pub fn place(region: Rect, size: area.Size) Rect {
    const below = region.y + @as(i32, @intCast(region.height)) + gap;
    const above = region.y - gap - height;
    const inside = region.y + @as(i32, @intCast(region.height)) - gap - height;
    const top = if (below + height <= size.height) below else if (above >= 0) above else inside;
    const centred = region.x + @divFloor(@as(i32, @intCast(region.width)) - width, 2);
    const max_left = @max(@as(i32, @intCast(size.width)) - width, 0);
    return .{ .x = std.math.clamp(centred, 0, max_left), .y = @max(top, 0), .width = width, .height = height };
}

/// The rectangle of `button` in a toolbar placed at `bar`.
pub fn buttonRect(bar: Rect, button: Button) Rect {
    const index: i32 = @backingInt(button);
    return .{
        .x = bar.x + padding + index * (button_width + padding),
        .y = bar.y + padding,
        .width = button_width,
        .height = button_height,
    };
}

/// The button under `x`, `y`, or null.
pub fn buttonAt(bar: Rect, x: f64, y: f64) ?Button {
    for (std.enums.values(Button)) |button| {
        if (area.contains(buttonRect(bar, button), x, y)) return button;
    }
    return null;
}

const output = area.Size{ .width = 1280, .height = 720 };

test "the toolbar goes under the region, else above, else inside" {
    const under = place(.{ .x = 400, .y = 100, .width = 480, .height = 100 }, output);
    try std.testing.expectEqual(@as(i32, 208), under.y);
    try std.testing.expectEqual(@as(i32, 400 + @divFloor(480 - width, 2)), under.x);
    const above = place(.{ .x = 0, .y = 600, .width = 100, .height = 110 }, output);
    try std.testing.expectEqual(@as(i32, 600 - 8 - height), above.y);
    try std.testing.expectEqual(@as(i32, 0), above.x);
    const inside = place(.{ .x = 0, .y = 0, .width = 1280, .height = 720 }, output);
    try std.testing.expectEqual(@as(i32, 720 - 8 - height), inside.y);
}

test "a point finds its button" {
    const bar = Rect{ .x = 100, .y = 50, .width = width, .height = height };
    const save = buttonRect(bar, .save);
    try std.testing.expectEqual(@as(?Button, .save), buttonAt(bar, @floatFromInt(save.x + 1), @floatFromInt(save.y + 1)));
    try std.testing.expectEqual(@as(?Button, null), buttonAt(bar, 100, 50));
    try std.testing.expectEqual(@as(?Tool, .redact), Button.redact.tool());
}
