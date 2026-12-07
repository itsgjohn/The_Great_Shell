// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws one lock surface: the theme's surface colour over the whole
//! monitor, a password field in the middle with one dot per typed character,
//! a status line under it, and above it the user name, the date and the big
//! time. Colours come from the theme: `error` marks a wrong password.

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const lock_state = @import("lock_state.zig");

const Font = @import("../text/font.zig").Font;

const Rect = shapes.Rect;

/// Size of the password field, in pixels.
const field_width = 320;
const field_height = 48;
const field_radius = 24;
/// The status line's height and its gap below the field.
const status_height = 28;
const status_gap = 12;
/// Height of the user name and date rows, and the gap between the rows above
/// the field.
const info_height = 28;
const info_gap = 8;
/// Diameter of one dot and the space it takes.
const dot_size = 10;
const dot_step = 18;
/// Dots beyond this many are not drawn, so they never leave the field.
const max_dots = 14;

/// Everything a lock surface shows.
pub const View = struct {
    /// Typed characters, shown as dots.
    dot_count: usize = 0,
    status: lock_state.Status = .none,
    caps_lock: bool = false,
    /// The words above the field; empty ones are not drawn.
    time: []const u8 = "",
    date: []const u8 = "",
    user: []const u8 = "",
};

/// Where the field and the status line go on a surface of this size.
pub const Layout = struct {
    field: Rect,
    status: Rect,
    user: Rect,
    date: Rect,
    time: Rect,

    /// The field is centred on the surface; the status line is under it and
    /// the user name, date and time (`time_height` high) are stacked above.
    pub fn compute(width: u32, height: u32, time_height: u32) Layout {
        const field = Rect{
            .x = centred(width, field_width),
            .y = centred(height, field_height),
            .width = field_width,
            .height = field_height,
        };
        const status = Rect{
            .x = 0,
            .y = field.y + field_height + status_gap,
            .width = width,
            .height = status_height,
        };
        const user = rowAbove(field, width, info_height);
        const date = rowAbove(user, width, info_height);
        const time = rowAbove(date, width, time_height);
        return .{ .field = field, .status = status, .user = user, .date = date, .time = time };
    }
};

// A full-width row of `row_height` just above `below`.
fn rowAbove(below: Rect, width: u32, row_height: u32) Rect {
    return .{
        .x = 0,
        .y = below.y - info_gap - @as(i32, @intCast(row_height)),
        .width = width,
        .height = row_height,
    };
}

fn centred(outer: u32, inner: u32) i32 {
    return @divTrunc(@as(i32, @intCast(outer)) - @as(i32, @intCast(inner)), 2);
}

/// Draws `view` onto a whole lock surface. `time_font` is the large font for
/// the time; null draws it in the normal one.
pub fn draw(kit: paint_kit.Kit, time_font: ?*Font, canvas: Canvas, view: View) !void {
    const palette = kit.palette;
    var time_kit = kit;
    if (time_font) |font| time_kit.font = font;
    const time_height: u32 = @intCast(time_kit.font.metrics().line_height);
    const layout = Layout.compute(canvas.width, canvas.height, time_height);
    canvas.fill(palette.surface);
    try drawCentred(time_kit, canvas, layout.time, view.time, palette.on_surface);
    try drawCentred(kit, canvas, layout.date, view.date, palette.on_surface_variant);
    try drawCentred(kit, canvas, layout.user, view.user, palette.primary);
    const border = if (view.status == .wrong_password) palette.@"error" else palette.surface_container_high;
    shapes.fillRoundedRect(canvas, layout.field, field_radius, border);
    shapes.fillRoundedRect(canvas, inset(layout.field, 2), field_radius, palette.surface_container);
    drawDots(canvas, layout.field, view.dot_count, palette.on_surface);
    const text = statusText(view) orelse return;
    const ink = if (view.status == .wrong_password or view.status == .check_failed) palette.@"error" else palette.on_surface_variant;
    try drawCentred(kit, canvas, layout.status, text, ink);
}

// Draws `text` in the middle of `row`; nothing for empty text.
fn drawCentred(kit: paint_kit.Kit, canvas: Canvas, row: Rect, text: []const u8, ink: theme.Rgb) !void {
    if (text.len == 0) return;
    const text_width: i32 = @intCast(try kit.font.measure(text));
    const x = centred(row.width, @intCast(text_width));
    try kit.drawText(canvas, x, row.y, row.height, text, ink);
}

fn inset(rect: Rect, by: u32) Rect {
    return .{
        .x = rect.x + @as(i32, @intCast(by)),
        .y = rect.y + @as(i32, @intCast(by)),
        .width = rect.width - 2 * by,
        .height = rect.height - 2 * by,
    };
}

fn drawDots(canvas: Canvas, field: Rect, count: usize, ink: theme.Rgb) void {
    const shown: u32 = @intCast(@min(count, max_dots));
    if (shown == 0) return;
    const row_width = shown * dot_step - (dot_step - dot_size);
    var x = field.x + centred(field.width, row_width);
    const y = field.y + centred(field.height, dot_size);
    for (0..shown) |_| {
        shapes.fillCircle(canvas, .{ .x = x, .y = y, .width = dot_size, .height = dot_size }, ink);
        x += dot_step;
    }
}

/// The status line's words, or null for none.
pub fn statusText(view: View) ?[]const u8 {
    return switch (view.status) {
        .checking => "Checking…",
        .wrong_password => "Wrong password",
        .waiting => "Too many tries, wait a moment",
        .check_failed => "Cannot check the password",
        .none => if (view.caps_lock) "Caps Lock is on" else null,
    };
}

test "the field is centred and the status line is under it" {
    const layout = Layout.compute(1280, 720, 100);
    try std.testing.expectEqual(@as(i32, 480), layout.field.x);
    try std.testing.expectEqual(@as(i32, 336), layout.field.y);
    try std.testing.expectEqual(layout.field.y + field_height + status_gap, layout.status.y);
}

test "the user, date and time are stacked above the field without overlap" {
    const layout = Layout.compute(1280, 720, 100);
    try std.testing.expect(layout.user.y + @as(i32, info_height) <= layout.field.y);
    try std.testing.expect(layout.date.y + @as(i32, info_height) <= layout.user.y);
    try std.testing.expect(layout.time.y + 100 <= layout.date.y);
    try std.testing.expect(layout.time.y > 0);
}

test "the status line names the state, caps lock only when nothing else" {
    try std.testing.expectEqualStrings("Wrong password", statusText(.{ .status = .wrong_password, .caps_lock = true }).?);
    try std.testing.expectEqualStrings("Caps Lock is on", statusText(.{ .caps_lock = true }).?);
    try std.testing.expectEqual(@as(?[]const u8, null), statusText(.{}));
}
