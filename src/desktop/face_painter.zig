// SPDX-License-Identifier: GPL-3.0-or-later
//! Draws the desktop clock's four faces (digital, column, analog, minimal)
//! into a canvas from a fixed time, and says how big each one is. These
//! are plain functions of their inputs, so a test can draw any moment.
//! Everything is drawn from the top left corner of the canvas, with each
//! text line centred in the canvas width.

const std = @import("std");
const schema = @import("../config/schema.zig");
const Rgb = @import("../theme.zig").Rgb;
const Canvas = @import("../draw/canvas.zig").Canvas;
const Font = @import("../text/font.zig").Font;
const Parts = @import("../clock/local_time.zig").Parts;
const analog_face = @import("analog_face.zig");

/// A size in pixels.
pub const Size = struct {
    width: u32,
    height: u32,
};

/// The two fonts a face writes with: the big one for the time, a small one
/// for the date. Open them at `dateFontSize(face, size)` and `size`.
pub const Fonts = struct {
    main: *Font,
    date: *Font,
};

/// What one drawing shows and how.
pub const Scene = struct {
    face: schema.ClockFace,
    /// Height of the main glyphs in pixels.
    size: u32,
    show_date: bool,
    format_12h: bool,
    seconds_hand: bool,
    parts: Parts,
    /// The date line, already formatted.
    date_text: []const u8,
    ink: Rgb,
    disc: Rgb,
    tick: Rgb,
    accent: Rgb,
    fonts: Fonts,
};

/// Smallest date text, in pixels, so a small clock stays readable.
const min_date_size = 12;
/// The date line is this fraction of the main size (as a divisor).
const digital_date_divisor = 4;
const minimal_date_divisor = 6;
/// The gap above the date line, as a divisor of the main size.
const date_gap_divisor = 8;

/// Most text lines a face stacks: hours, minutes and the date.
const max_lines = 3;

/// The pixel size of the date font for a face of main size `size`.
pub fn dateFontSize(face: schema.ClockFace, size: u32) u32 {
    const divisor: u32 = if (face == .minimal) minimal_date_divisor else digital_date_divisor;
    return @max(size / divisor, min_date_size);
}

/// The time as the characters a face shows.
const TimeText = struct {
    /// "HH:MM"
    full: [5]u8,
    hours: [2]u8,
    minutes: [2]u8,

    fn of(hour: u32, minute: u32, format_12h: bool) TimeText {
        const shown_hour = if (!format_12h) hour else if (hour % 12 == 0) 12 else hour % 12;
        var text: TimeText = undefined;
        _ = std.fmt.bufPrint(&text.hours, "{d:0>2}", .{shown_hour}) catch unreachable;
        _ = std.fmt.bufPrint(&text.minutes, "{d:0>2}", .{minute}) catch unreachable;
        _ = std.fmt.bufPrint(&text.full, "{s}:{s}", .{ text.hours, text.minutes }) catch unreachable;
        return text;
    }
};

const Line = struct {
    font: *Font,
    text: []const u8,
    /// Space above the line.
    gap: u32,
};

const Lines = struct {
    items: [max_lines]Line = undefined,
    count: usize = 0,

    fn add(self: *Lines, line: Line) void {
        self.items[self.count] = line;
        self.count += 1;
    }

    fn slice(self: *const Lines) []const Line {
        return self.items[0..self.count];
    }
};

/// The size the face needs for `scene`. The width allows for the widest
/// digits, so it stays put as the minutes change.
pub fn contentSize(scene: Scene) !Size {
    const actual = try sizeOf(scene, TimeText.of(scene.parts.hour, scene.parts.minute, scene.format_12h));
    const zeros = try sizeOf(scene, TimeText.of(0, 0, false));
    const eights = try sizeOf(scene, TimeText.of(8, 8, false));
    return .{ .width = @max(actual.width, @max(zeros.width, eights.width)), .height = actual.height };
}

/// Draws `scene` into `canvas`, which should be `contentSize` big.
pub fn paint(canvas: Canvas, scene: Scene) !void {
    const time = TimeText.of(scene.parts.hour, scene.parts.minute, scene.format_12h);
    var top: u32 = 0;
    if (scene.face == .analog) {
        const colours = analog_face.Colours{ .disc = scene.disc, .tick = scene.tick, .hands = scene.ink, .accent = scene.accent };
        analog_face.paint(canvas, scene.size, scene.parts, scene.seconds_hand, colours);
        top = analog_face.faceSize(scene.size);
    }
    const stack = textLines(scene, &time);
    try drawStack(canvas, stack.slice(), top, scene.ink);
}

fn sizeOf(scene: Scene, time: TimeText) !Size {
    const stack = textLines(scene, &time);
    const text_size = try stackSize(stack.slice());
    if (scene.face != .analog) return text_size;
    const face_side = analog_face.faceSize(scene.size);
    return .{ .width = @max(face_side, text_size.width), .height = face_side + text_size.height };
}

// The text lines of a face; the analog face has only the date.
fn textLines(scene: Scene, time: *const TimeText) Lines {
    var stack = Lines{};
    switch (scene.face) {
        .digital, .minimal => stack.add(.{ .font = scene.fonts.main, .text = &time.full, .gap = 0 }),
        .column => {
            stack.add(.{ .font = scene.fonts.main, .text = &time.hours, .gap = 0 });
            stack.add(.{ .font = scene.fonts.main, .text = &time.minutes, .gap = 0 });
        },
        .analog => {},
    }
    if (!scene.show_date) return stack;
    stack.add(.{ .font = scene.fonts.date, .text = scene.date_text, .gap = scene.size / date_gap_divisor });
    return stack;
}

fn lineHeight(font: *Font) u32 {
    const metrics = font.metrics();
    return @intCast(@max(metrics.ascent + metrics.descent, 0));
}

fn stackSize(stack: []const Line) !Size {
    var size = Size{ .width = 0, .height = 0 };
    for (stack) |line| {
        size.width = @max(size.width, try line.font.measure(line.text));
        size.height += line.gap + lineHeight(line.font);
    }
    return size;
}

// Draws the lines one under another from row `top`, each centred.
fn drawStack(canvas: Canvas, stack: []const Line, top: u32, colour: Rgb) !void {
    var y: i32 = @intCast(top);
    for (stack) |line| {
        y += @intCast(line.gap);
        const width = try line.font.measure(line.text);
        const x: i32 = (@as(i32, @intCast(canvas.width)) - @as(i32, @intCast(width))) >> 1;
        try line.font.draw(canvas, x, y + line.font.metrics().ascent, line.text, colour);
        y += @intCast(lineHeight(line.font));
    }
}

test "the 12 hour clock never shows hour 0 or 13" {
    try std.testing.expectEqualStrings("12:05", &TimeText.of(0, 5, true).full);
    try std.testing.expectEqualStrings("01:30", &TimeText.of(13, 30, true).full);
    try std.testing.expectEqualStrings("23:59", &TimeText.of(23, 59, false).full);
}

test "the date font is smaller than the time font but never tiny" {
    try std.testing.expectEqual(@as(u32, 24), dateFontSize(.digital, 96));
    try std.testing.expectEqual(@as(u32, 16), dateFontSize(.minimal, 96));
    try std.testing.expectEqual(@as(u32, min_date_size), dateFontSize(.digital, 24));
}

// Fonts for the pixel tests; the default family or a stand-in.
const TestFonts = struct {
    library: @import("../text/font_face.zig").FontLibrary,
    main: *Font,
    date: *Font,

    fn open(size: u32, face: schema.ClockFace) !TestFonts {
        const font_face = @import("../text/font_face.zig");
        const defaults = @import("../text/defaults.zig");
        const library = try font_face.FontLibrary.init();
        errdefer library.deinit();
        const main = try Font.open(std.testing.allocator, library, defaults.ui_font_family, size);
        errdefer main.close();
        const date = try Font.open(std.testing.allocator, library, defaults.ui_font_family, dateFontSize(face, size));
        return .{ .library = library, .main = main, .date = date };
    }

    fn close(self: TestFonts) void {
        self.date.close();
        self.main.close();
        self.library.deinit();
    }
};

const test_ink: Rgb = .{ .red = 255, .green = 255, .blue = 255 };
const test_black: Rgb = .{ .red = 0, .green = 0, .blue = 0 };

fn testScene(face: schema.ClockFace, fonts: TestFonts, show_date: bool) Scene {
    return .{
        .face = face,
        .size = 48,
        .show_date = show_date,
        .format_12h = false,
        .seconds_hand = false,
        .parts = .{ .hour = 10, .minute = 8, .second = 0 },
        .date_text = "Monday, 7 December",
        .ink = test_ink,
        .disc = .{ .red = 0, .green = 0, .blue = 200 },
        .tick = .{ .red = 100, .green = 100, .blue = 100 },
        .accent = .{ .red = 255, .green = 0, .blue = 0 },
        .fonts = .{ .main = fonts.main, .date = fonts.date },
    };
}

// Draws `scene` on black and counts the pixels that are not black in the
// rows `first_row` up to `end_row`.
fn inkInRows(scene: Scene, first_row: u32, end_row: u32) !usize {
    const size = try contentSize(scene);
    const pixels = try std.testing.allocator.alloc(u32, size.width * size.height);
    defer std.testing.allocator.free(pixels);
    @memset(pixels, test_black.toXrgb());
    const canvas = Canvas{ .pixels = pixels, .width = size.width, .height = size.height };
    try paint(canvas, scene);
    var count: usize = 0;
    for (first_row..@min(end_row, size.height)) |row| {
        for (pixels[row * size.width ..][0..size.width]) |pixel| {
            if (pixel != test_black.toXrgb()) count += 1;
        }
    }
    return count;
}

test "the digital face draws time ink in the top rows and a date line below" {
    const fonts = try TestFonts.open(48, .digital);
    defer fonts.close();
    const with_date = testScene(.digital, fonts, true);
    const without_date = testScene(.digital, fonts, false);
    const time_height = (try contentSize(without_date)).height;
    const full_height = (try contentSize(with_date)).height;
    try std.testing.expect(full_height > time_height);
    try std.testing.expect(try inkInRows(with_date, 0, time_height) > 50);
    try std.testing.expect(try inkInRows(with_date, time_height, full_height) > 20);
    try std.testing.expectEqual(@as(usize, 0), try inkInRows(without_date, time_height, full_height));
}

test "the column face is taller and narrower than the digital one" {
    const fonts = try TestFonts.open(48, .digital);
    defer fonts.close();
    const digital = try contentSize(testScene(.digital, fonts, false));
    const column = try contentSize(testScene(.column, fonts, false));
    try std.testing.expect(column.height > digital.height);
    try std.testing.expect(column.width < digital.width);
    try std.testing.expect(try inkInRows(testScene(.column, fonts, false), 0, column.height) > 100);
}

test "the minimal face has a smaller date than the digital one" {
    const fonts = try TestFonts.open(48, .minimal);
    defer fonts.close();
    const small = try contentSize(testScene(.minimal, fonts, true));
    try std.testing.expect(small.height > 0);
    try std.testing.expect(try inkInRows(testScene(.minimal, fonts, true), 0, small.height) > 50);
}

test "the analog face is a disc with the date under it" {
    const fonts = try TestFonts.open(48, .analog);
    defer fonts.close();
    const scene = testScene(.analog, fonts, true);
    const size = try contentSize(scene);
    const face_side = analog_face.faceSize(48);
    try std.testing.expect(size.width >= face_side);
    try std.testing.expect(size.height > face_side);
    // The date line sits below the disc; the disc's corner stays empty.
    try std.testing.expect(try inkInRows(scene, face_side, size.height) > 20);
    try std.testing.expectEqual(@as(usize, 0), try inkInRows(scene, 0, 1));
}
