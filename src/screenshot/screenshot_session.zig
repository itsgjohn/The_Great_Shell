// SPDX-License-Identifier: GPL-3.0-or-later
//! One open screenshot: the frozen pictures of every output, what the user
//! is choosing on them, the marks drawn on a chosen region, and the picture
//! that is saved at the end. Keys and pointer input come in here and say
//! whether the overlay must be drawn again, and whether to save or cancel.
//! Pure (no compositor), so it is tested directly.

const std = @import("std");
const theme = @import("../theme.zig");
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const Picture = @import("../wayland/capture_pixels.zig").Picture;
const Canvas = @import("../draw/canvas.zig").Canvas;
const area = @import("area.zig");
const selection_module = @import("selection.zig");
const annotations_module = @import("annotations.zig");
const toolbar = @import("toolbar.zig");

const Selection = selection_module.Selection;
const Target = selection_module.Target;
const Annotations = annotations_module.Annotations;
const Tool = annotations_module.Tool;
const Rect = area.Rect;

/// Line width of the marks, in surface pixels.
pub const mark_width = 4;
/// Side of a redaction block, in surface pixels.
pub const redact_block = 16;
/// How far an arrow key moves or resizes the region, in surface pixels.
const nudge_step = 1;

/// The `XKB_KEY_*` symbols the tool reacts to.
const keys = struct {
    const escape: u32 = 0xff1b;
    const enter: u32 = 0xff0d;
    const keypad_enter: u32 = 0xff8d;
    const space: u32 = 0x20;
    const left: u32 = 0xff51;
    const up: u32 = 0xff52;
    const right: u32 = 0xff53;
    const down: u32 = 0xff54;
};

/// What an input asks of the tool.
pub const Finish = enum { none, save, cancel };

/// The answer to one input.
pub const Response = struct {
    /// The overlay must be drawn again.
    changed: bool = false,
    finish: Finish = .none,
};

/// What one output's overlay shows.
pub const Scene = struct {
    /// Shown clear and outlined; the rest is dimmed.
    clear: ?Rect = null,
    /// The marks, drawn at `clear`'s corner; set once a region is chosen.
    marks: ?*const Annotations = null,
    /// The toolbar's place; set once a region is chosen.
    toolbar: ?Rect = null,
    /// The drawing tool picked on the toolbar.
    tool: ?Tool = null,
    /// The mode named in the hint; set on the keyboard's output while choosing.
    hint: ?selection_module.Mode = null,
};

/// A saved picture's pixels. Free with `deinit`.
pub const Rendered = struct {
    pixels: []u32,
    width: u32,
    height: u32,

    /// Frees the pixels with the allocator that made them.
    pub fn deinit(self: *Rendered, allocator: std.mem.Allocator) void {
        allocator.free(self.pixels);
        self.* = undefined;
    }
};

/// One open screenshot. Owns its pictures; free with `deinit`.
pub const Session = struct {
    pictures: [selection_module.max_outputs]Picture = undefined,
    picture_count: usize,
    /// The output whose overlay takes the keyboard.
    keyboard_output: usize,
    selection: Selection,
    annotations: Annotations = .{},
    tool: ?Tool = null,
    /// What output or window mode picked; the region in region mode.
    chosen: ?Target = null,

    /// Takes over `pictures` (one per output, in output order), which
    /// `deinit` frees. Surfaces start at the pictures' sizes until
    /// `setSurfaceSize` says otherwise.
    pub fn init(pictures: []const Picture, mode: selection_module.Mode, keyboard_output: usize) Session {
        const count = @min(pictures.len, selection_module.max_outputs);
        var sizes: [selection_module.max_outputs]area.Size = undefined;
        for (pictures[0..count], 0..) |picture, index| sizes[index] = .{ .width = picture.width, .height = picture.height };
        var session = Session{
            .picture_count = count,
            .keyboard_output = @min(keyboard_output, count -| 1),
            .selection = Selection.init(mode, sizes[0..count]),
        };
        @memcpy(session.pictures[0..count], pictures[0..count]);
        return session;
    }

    /// Frees the pictures with `allocator`, the one that captured them.
    pub fn deinit(self: *Session, allocator: std.mem.Allocator) void {
        for (self.pictures[0..self.picture_count]) |*picture| picture.deinit(allocator);
        self.* = undefined;
    }

    /// The frozen picture of `output`.
    pub fn frozenPicture(self: *const Session, output: usize) Picture {
        return self.pictures[output];
    }

    /// Records the configured surface size of `output`, in which pointer
    /// positions arrive.
    pub fn setSurfaceSize(self: *Session, output: usize, size: area.Size) void {
        if (output >= self.picture_count) return;
        self.selection.sizes[output] = size;
    }

    /// Handles one key event.
    pub fn handleKey(self: *Session, key: KeyEvent.Key) Response {
        if (key.state == .released) return .{};
        if (key.state == .repeated and !isArrow(key.symbol)) return .{};
        switch (key.symbol) {
            keys.escape => return .{ .finish = .cancel },
            keys.enter, keys.keypad_enter => return self.confirm(),
            keys.space => {
                self.selection.cycleMode();
                self.annotations.clear();
                self.tool = null;
                return .{ .changed = true };
            },
            keys.left => return self.nudge(-nudge_step, 0, key.modifiers.shift),
            keys.right => return self.nudge(nudge_step, 0, key.modifiers.shift),
            keys.up => return self.nudge(0, -nudge_step, key.modifiers.shift),
            keys.down => return self.nudge(0, nudge_step, key.modifiers.shift),
            else => return self.letterKey(key),
        }
    }

    // R, A, P and X pick a tool; Ctrl+Z undoes the newest mark.
    fn letterKey(self: *Session, key: KeyEvent.Key) Response {
        if (!self.selection.confirmed) return .{};
        const letter = std.ascii.toLower(std.math.cast(u8, key.symbol) orelse return .{});
        if (key.modifiers.ctrl) {
            if (letter != 'z') return .{};
            return self.press(.undo);
        }
        return switch (letter) {
            'r' => self.press(.rect),
            'a' => self.press(.arrow),
            'p' => self.press(.pen),
            'x' => self.press(.redact),
            else => .{},
        };
    }

    // Enter saves the confirmed region, or what output or window mode hovers.
    fn confirm(self: *Session) Response {
        if (self.selection.confirmed) {
            self.chosen = self.selection.region;
            return .{ .finish = .save };
        }
        const hover = self.selection.hover orelse return .{};
        self.chosen = hover;
        return .{ .finish = .save };
    }

    // Moving the region would leave its marks behind, so it is fixed once marked.
    fn nudge(self: *Session, dx: i32, dy: i32, resize: bool) Response {
        if (self.annotations.mark_count > 0) return .{};
        return .{ .changed = self.selection.nudge(dx, dy, resize) };
    }

    /// Does what a toolbar button (or its key) does.
    pub fn press(self: *Session, button: toolbar.Button) Response {
        if (button.tool()) |picked| {
            self.tool = if (self.tool == picked) null else picked;
            return .{ .changed = true };
        }
        switch (button) {
            .undo => self.annotations.undo(),
            .save => return self.confirm(),
            .cancel => return .{ .finish = .cancel },
            else => {},
        }
        return .{ .changed = true };
    }

    /// The pointer moved to `x`, `y` on `output`.
    pub fn pointerMotion(self: *Session, output: usize, x: f64, y: f64) Response {
        if (self.annotations.drawing) {
            self.annotations.extend(self.regionPoint(x, y));
            return .{ .changed = true };
        }
        return .{ .changed = self.selection.motion(output, x, y) };
    }

    /// The left button went down at `x`, `y` on `output`.
    pub fn pointerPress(self: *Session, output: usize, x: f64, y: f64) Response {
        if (self.selection.confirmed) {
            const region = self.selection.region.?;
            if (region.output == output) {
                if (self.toolbarRect()) |bar| {
                    if (toolbar.buttonAt(bar, x, y)) |button| return self.press(button);
                }
                if (area.contains(region.rect, x, y)) return self.startMark(x, y);
            }
            self.annotations.clear();
        }
        const picked = self.selection.press(output, x, y) orelse return .{ .changed = true };
        self.chosen = picked;
        return .{ .finish = .save };
    }

    fn startMark(self: *Session, x: f64, y: f64) Response {
        const tool = self.tool orelse return .{};
        self.annotations.begin(tool, self.regionPoint(x, y));
        return .{ .changed = true };
    }

    /// The left button came up.
    pub fn pointerRelease(self: *Session) Response {
        if (self.annotations.drawing) {
            self.annotations.finish();
            return .{ .changed = true };
        }
        return .{ .changed = self.selection.release() };
    }

    // `x`, `y` relative to the region's corner, kept inside the region so
    // marks never spill over its edges.
    fn regionPoint(self: *const Session, x: f64, y: f64) annotations_module.Point {
        const rect = self.selection.region.?.rect;
        const local_x = std.math.clamp(x - @as(f64, @floatFromInt(rect.x)), 0, @as(f64, @floatFromInt(rect.width)));
        const local_y = std.math.clamp(y - @as(f64, @floatFromInt(rect.y)), 0, @as(f64, @floatFromInt(rect.height)));
        return .{ .x = @floatCast(local_x), .y = @floatCast(local_y) };
    }

    /// Where the toolbar is, once a region is confirmed.
    pub fn toolbarRect(self: *const Session) ?Rect {
        if (!self.selection.confirmed) return null;
        const region = self.selection.region.?;
        return toolbar.place(region.rect, self.selection.sizes[region.output]);
    }

    /// What the overlay of `output` shows.
    pub fn sceneFor(self: *const Session, output: usize) Scene {
        var scene = Scene{ .clear = self.selection.clearOn(output) };
        const on_region = if (self.selection.region) |region| region.output == output else false;
        if (self.selection.confirmed and on_region) {
            scene.marks = &self.annotations;
            scene.toolbar = self.toolbarRect();
            scene.tool = self.tool;
        } else if (output == self.keyboard_output) {
            scene.hint = self.selection.mode;
        }
        return scene;
    }

    /// The chosen part of its frozen picture, with the marks drawn in at
    /// the picture's scale. Null when nothing is chosen. The caller owns it.
    pub fn render(self: *const Session, allocator: std.mem.Allocator, style: annotations_module.Style) !?Rendered {
        const target = self.chosen orelse return null;
        const source = self.pictures[target.output];
        const surface_size = self.selection.sizes[target.output];
        const picture_size = area.Size{ .width = source.width, .height = source.height };
        const rect = area.clampTo(area.scaled(target.rect, surface_size, picture_size), picture_size);
        if (area.isEmpty(rect)) return null;

        const pixels = try allocator.alloc(u32, @as(usize, rect.width) * rect.height);
        errdefer allocator.free(pixels);
        for (0..rect.height) |row| {
            const from = (@as(usize, @intCast(rect.y)) + row) * source.width + @as(usize, @intCast(rect.x));
            @memcpy(pixels[row * rect.width ..][0..rect.width], source.pixels[from..][0..rect.width]);
        }
        const canvas = Canvas{ .pixels = pixels, .width = rect.width, .height = rect.height };
        const scale = @as(f32, @floatFromInt(source.width)) / @as(f32, @floatFromInt(@max(surface_size.width, 1)));
        self.annotations.draw(canvas, .{ .scale = scale }, style);
        return .{ .pixels = pixels, .width = rect.width, .height = rect.height };
    }
};

/// The look of the marks in `palette`.
pub fn markStyle(palette: *const theme.Palette) annotations_module.Style {
    return .{ .colour = palette.primary, .width = mark_width, .block = redact_block };
}

fn isArrow(symbol: u32) bool {
    return symbol == keys.left or symbol == keys.right or symbol == keys.up or symbol == keys.down;
}

const testing = std.testing;

fn testSession(mode: selection_module.Mode) !Session {
    const pixels = try testing.allocator.alloc(u32, 40 * 20);
    for (0..20) |row| {
        for (0..40) |column| pixels[row * 40 + column] = if (column < 20) 0xff0000 else 0x0000ff;
    }
    const pictures = [_]Picture{.{ .width = 40, .height = 20, .pixels = pixels }};
    return Session.init(&pictures, mode, 0);
}

fn keyPress(symbol: u32) KeyEvent.Key {
    return .{ .symbol = symbol, .text = .{}, .modifiers = .{}, .state = .pressed };
}

test "a dragged region is saved with Enter, cropped from the frozen picture" {
    var session = try testSession(.region);
    defer session.deinit(testing.allocator);
    _ = session.pointerPress(0, 15, 5);
    _ = session.pointerMotion(0, 25, 10);
    try testing.expect(session.pointerRelease().changed);
    try testing.expect(session.sceneFor(0).toolbar != null);
    try testing.expectEqual(Finish.save, session.handleKey(keyPress(keys.enter)).finish);

    var rendered = (try session.render(testing.allocator, markStyle(&theme.Palette{}))).?;
    defer rendered.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 10), rendered.width);
    try testing.expectEqual(@as(u32, 5), rendered.height);
    try testing.expectEqual(@as(u32, 0xff0000), rendered.pixels[0]);
    try testing.expectEqual(@as(u32, 0x0000ff), rendered.pixels[9]);
}

test "Escape cancels and a click in output mode saves the output" {
    var session = try testSession(.output);
    defer session.deinit(testing.allocator);
    try testing.expectEqual(Finish.cancel, session.handleKey(keyPress(keys.escape)).finish);
    try testing.expectEqual(Finish.save, session.pointerPress(0, 3, 3).finish);
    var rendered = (try session.render(testing.allocator, markStyle(&theme.Palette{}))).?;
    defer rendered.deinit(testing.allocator);
    try testing.expectEqual(@as(u32, 40), rendered.width);
}

test "a picked tool draws marks into the saved picture, and undo removes them" {
    var session = try testSession(.region);
    defer session.deinit(testing.allocator);
    _ = session.pointerPress(0, 0, 0);
    _ = session.pointerMotion(0, 40, 20);
    _ = session.pointerRelease();
    _ = session.handleKey(keyPress('r'));
    try testing.expectEqual(@as(?Tool, .rect), session.tool);
    _ = session.pointerPress(0, 2, 2);
    _ = session.pointerMotion(0, 12, 12);
    _ = session.pointerRelease();
    try testing.expectEqual(@as(usize, 1), session.annotations.mark_count);
    // Marked regions no longer move with the arrows.
    try testing.expect(!session.handleKey(keyPress(keys.right)).changed);
    _ = session.handleKey(keyPress(keys.enter));
    const style = markStyle(&theme.Palette{});
    var rendered = (try session.render(testing.allocator, style)).?;
    defer rendered.deinit(testing.allocator);
    try testing.expectEqual(style.colour.toXrgb(), rendered.pixels[7 * 40 + 2]);

    var undo_key = keyPress('z');
    undo_key.modifiers.ctrl = true;
    _ = session.handleKey(undo_key);
    try testing.expectEqual(@as(usize, 0), session.annotations.mark_count);
}
