// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws one row of a settings page: a setting (label, help line, its
//! control and a Reset button), an item of an ordered list (name, Up, Down,
//! Remove) or a list's add row (`<` name `>`, Add). The focused row is
//! lit; a text field being typed into shows the typed text and a cursor.

const std = @import("std");
const theme = @import("../theme.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const toggle_button = @import("../popout/widgets/toggle_button.zig");
const catalog = @import("catalog.zig");
const value_edit = @import("value_edit.zig");
const settings_layout = @import("settings_layout.zig");
const settings_window = @import("settings_window.zig");
const settings_writes = @import("settings_writes.zig");

const Rect = shapes.Rect;
const View = settings_window.View;
const RowPart = settings_layout.RowPart;

/// Corner radius of a row's highlight and of fields and buttons.
const row_radius = 10;
const control_radius = 8;
/// Space between a row's edge and its text, and inside a field.
const text_inset = 10;
/// Height of the label line; the help line takes the rest of the row.
const label_line_height = 30;
/// Side of the colour swatch drawn in colour and role fields.
const swatch_size = 16;
/// Drawn after the typed text while a field is being edited.
const cursor_text = "|";

/// Draws row `index` of `view`'s page into `rect`.
pub fn drawRow(kit: paint_kit.Kit, canvas: Canvas, rect: Rect, view: *const View, index: usize) !void {
    const palette = kit.palette;
    const stop = view.stops.items[index];
    const section = &catalog.sections[view.section];
    const setting = &section.settings[stop.setting];
    const focused = view.pane == .rows and view.focus == index;
    if (focused) shapes.fillRoundedRect(canvas, rect, row_radius, palette.surface_container_highest);
    const current = settings_writes.textOf(view.config, section.name, setting.key);
    const row = RowContext{ .kit = kit, .canvas = canvas, .rect = rect, .view = view, .index = index };
    switch (stop.part) {
        .value => try row.drawSetting(setting, current.slice()),
        .item => |item| try row.drawItem(value_edit.itemAt(current.slice(), item) orelse ""),
        .add => {
            // Only the focused add row has a pick of its own; the others show
            // the name they would start on.
            const pick = if (focused) view.add_pick else settings_writes.firstMissing(view.config, section.name, setting);
            try row.drawAdd(setting.kind.module_list[pick % setting.kind.module_list.len]);
        },
    }
}

const RowContext = struct {
    kit: paint_kit.Kit,
    canvas: Canvas,
    rect: Rect,
    view: *const View,
    index: usize,

    fn drawSetting(self: RowContext, setting: *const catalog.Setting, current: []const u8) !void {
        const palette = self.kit.palette;
        const label_row = Rect{ .x = self.rect.x, .y = self.rect.y, .width = self.rect.width, .height = label_line_height };
        const help_row = Rect{ .x = self.rect.x, .y = self.rect.y + label_line_height, .width = self.rect.width, .height = self.rect.height - label_line_height };
        // Label and help keep clear of the value control on their right.
        const room: u32 = @intCast(@max(0, settings_layout.valueArea(self.rect).x - text_inset - (self.rect.x + text_inset)));
        const label = try fitHead(self.kit, setting.label, room);
        const help = try fitHead(self.kit, setting.help, room);
        try self.kit.drawText(self.canvas, self.rect.x + text_inset, label_row.y, label_row.height, label, palette.on_surface);
        try self.kit.drawText(self.canvas, self.rect.x + text_inset, help_row.y, help_row.height, help, palette.on_surface_variant);
        try self.drawValue(setting.kind, current);
        try self.drawButton(settings_layout.sideButton(self.rect), "Reset", .reset);
    }

    fn drawValue(self: RowContext, kind: catalog.Kind, current: []const u8) !void {
        const area = settings_layout.valueArea(self.rect);
        switch (kind) {
            .toggle => {
                const x = area.x + @as(i32, @intCast(area.width)) - toggle_button.width;
                const y = area.y + @divTrunc(@as(i32, @intCast(area.height)) - toggle_button.height, 2);
                toggle_button.draw(self.canvas, self.kit.palette, x, y, std.mem.eql(u8, current, "true"));
            },
            .int, .float => try self.drawStepper(current, "-", "+", null),
            .choice => try self.drawStepper(current, "<", ">", null),
            .role => try self.drawStepper(current, "<", ">", self.kit.palette.colourOf(current)),
            .text, .path, .name_list => try self.drawField(current, null),
            .colour => try self.drawField(current, theme.Rgb.parseHex(current)),
            .module_list => {},
        }
    }

    // `-` value `+` (or `<` value `>`), the value centred, with a swatch
    // before it for a role.
    fn drawStepper(self: RowContext, current: []const u8, down: []const u8, up: []const u8, swatch: ?theme.Rgb) !void {
        const palette = self.kit.palette;
        const area = settings_layout.valueArea(self.rect);
        shapes.fillRoundedRect(self.canvas, area, control_radius, palette.surface_container_low);
        try self.drawButton(settings_layout.decreaseArea(self.rect), down, .decrease);
        try self.drawButton(settings_layout.increaseArea(self.rect), up, .increase);
        const inner_width = area.width - 2 * settings_layout.step_button_width;
        var x = area.x + settings_layout.step_button_width;
        if (swatch) |colour| {
            self.drawSwatch(x + text_inset / 2, area, colour);
            x += swatch_size + text_inset;
        }
        const shown = try fitTail(self.kit, current, inner_width - swatch_size - text_inset);
        const text_width: i32 = @intCast(try self.kit.font.measure(shown));
        const centred = area.x + @divTrunc(@as(i32, @intCast(area.width)) - text_width, 2);
        try self.kit.drawText(self.canvas, @max(x, centred), area.y, area.height, shown, palette.on_surface);
    }

    // A text field; while it is being typed into it shows the typed text
    // and a cursor, framed in the primary colour.
    fn drawField(self: RowContext, current: []const u8, swatch: ?theme.Rgb) !void {
        const palette = self.kit.palette;
        const area = settings_layout.valueArea(self.rect);
        const editing = if (self.view.edit) |edit| edit.stop == self.index else false;
        if (editing) shapes.fillRoundedRect(self.canvas, area, control_radius, palette.primary);
        const inner = shrunk(area, if (editing) 1 else 0);
        shapes.fillRoundedRect(self.canvas, inner, control_radius, palette.surface_container_low);
        var x = area.x + text_inset;
        if (swatch) |colour| {
            self.drawSwatch(x, area, colour);
            x += swatch_size + text_inset;
        }
        const room = area.width -| @as(u32, @intCast(x - area.x + text_inset));
        if (!editing) {
            const shown = try fitTail(self.kit, current, room);
            return self.kit.drawText(self.canvas, x, area.y, area.height, shown, palette.on_surface);
        }
        const typed = self.view.edit.?.text.slice();
        const cursor_width = try self.kit.font.measure(cursor_text);
        const shown = try fitTail(self.kit, typed, room -| cursor_width);
        try self.kit.drawText(self.canvas, x, area.y, area.height, shown, palette.on_surface);
        const after: i32 = @intCast(try self.kit.font.measure(shown));
        try self.kit.drawText(self.canvas, x + after, area.y, area.height, cursor_text, palette.primary);
    }

    fn drawItem(self: RowContext, name: []const u8) !void {
        try self.kit.drawText(self.canvas, self.rect.x + text_inset, self.rect.y, self.rect.height, name, self.kit.palette.on_surface);
        try self.drawButton(settings_layout.moveUpArea(self.rect), "Up", .move_up);
        try self.drawButton(settings_layout.moveDownArea(self.rect), "Down", .move_down);
        try self.drawButton(settings_layout.sideButton(self.rect), "Remove", .remove);
    }

    fn drawAdd(self: RowContext, picked: []const u8) !void {
        const palette = self.kit.palette;
        try self.kit.drawText(self.canvas, self.rect.x + text_inset, self.rect.y, self.rect.height, "Add a module", palette.on_surface_variant);
        try self.drawStepper(picked, "<", ">", null);
        try self.drawButton(settings_layout.sideButton(self.rect), "Add", .add_item);
    }

    // A small rounded button with a centred caption, lit under the pointer.
    fn drawButton(self: RowContext, area: Rect, caption: []const u8, part: RowPart) !void {
        const palette = self.kit.palette;
        const hovered = isHoveredPart(self.view, self.index, part);
        const fill = paint_kit.lifted(palette.surface_container_high, palette.on_surface, if (hovered) 1 else 0);
        shapes.fillRoundedRect(self.canvas, area, control_radius, fill);
        const width: i32 = @intCast(try self.kit.font.measure(caption));
        const x = area.x + @divTrunc(@as(i32, @intCast(area.width)) - width, 2);
        try self.kit.drawText(self.canvas, x, area.y, area.height, caption, palette.on_surface);
    }

    fn drawSwatch(self: RowContext, x: i32, area: Rect, colour: theme.Rgb) void {
        const y = area.y + @divTrunc(@as(i32, @intCast(area.height)) - swatch_size, 2);
        const outer = Rect{ .x = x, .y = y, .width = swatch_size, .height = swatch_size };
        shapes.fillRoundedRect(self.canvas, outer, swatch_size / 4, self.kit.palette.outline);
        shapes.fillRoundedRect(self.canvas, shrunk(outer, 1), swatch_size / 4, colour);
    }
};

fn isHoveredPart(view: *const View, index: usize, part: RowPart) bool {
    const hover = view.hover orelse return false;
    return switch (hover) {
        .row => |row| row.stop == index and row.part == part,
        else => false,
    };
}

fn shrunk(area: Rect, by: u32) Rect {
    return .{ .x = area.x + @as(i32, @intCast(by)), .y = area.y + @as(i32, @intCast(by)), .width = area.width -| 2 * by, .height = area.height -| 2 * by };
}

// The longest end of `text` that fits in `width` pixels, so the end of a
// long path (and the cursor while typing) stays in view.
fn fitTail(kit: paint_kit.Kit, text: []const u8, width: u32) ![]const u8 {
    var start: usize = 0;
    while (start < text.len and try kit.font.measure(text[start..]) > width) {
        start += std.unicode.utf8ByteSequenceLength(text[start]) catch 1;
    }
    return text[@min(start, text.len)..];
}

// The longest start of `text` that fits in `width` pixels, cut at a word
// boundary when there is one.
fn fitHead(kit: paint_kit.Kit, text: []const u8, width: u32) ![]const u8 {
    var end = text.len;
    while (end > 0 and try kit.font.measure(text[0..end]) > width) {
        end = std.mem.lastIndexOfScalar(u8, text[0 .. end - 1], ' ') orelse end - 1;
    }
    return text[0..end];
}

test "a shrunk rectangle keeps its centre" {
    const area = shrunk(.{ .x = 10, .y = 10, .width = 20, .height = 8 }, 2);
    try std.testing.expectEqual(Rect{ .x = 12, .y = 12, .width = 16, .height = 4 }, area);
}
