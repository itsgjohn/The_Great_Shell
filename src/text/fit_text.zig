// SPDX-License-Identifier: GPL-3.0-or-later
//! Shortens a string so it fits a pixel width, for window titles.

const std = @import("std");
const Font = @import("font.zig").Font;
const font_face = @import("font_face.zig");
const defaults = @import("defaults.zig");

/// The ellipsis appended to a cut string.
pub const ellipsis = "\u{2026}";
/// Largest string `fitText` produces; callers size their buffer with it.
pub const buffer_capacity = 512;

/// Returns `text` if it is at most `max_width` pixels wide. Otherwise returns
/// the longest prefix, cut at a UTF-8 boundary, with "…" appended that still
/// fits (or just "…" when nothing fits). The result lives in `buffer`, which
/// the caller owns; `text` itself is never copied when it fits.
pub fn fitText(font: *Font, text: []const u8, max_width: u32, buffer: []u8) ![]const u8 {
    if (try font.measure(text) <= max_width) return text;

    // Binary search over character boundaries: width grows with the prefix.
    var low: usize = 0; // longest known fitting prefix length
    var high: usize = text.len; // known too long
    while (high - low > 1) {
        const middle = boundaryAtOrBefore(text, low + (high - low) / 2);
        if (middle <= low) break;
        if (try fitsWithEllipsis(font, text[0..middle], max_width, buffer)) {
            low = middle;
        } else {
            high = middle;
        }
    }
    if (low + ellipsis.len > buffer.len) return error.BufferTooSmall;
    @memcpy(buffer[0..low], text[0..low]);
    @memcpy(buffer[low..][0..ellipsis.len], ellipsis);
    return buffer[0 .. low + ellipsis.len];
}

fn fitsWithEllipsis(font: *Font, prefix: []const u8, max_width: u32, buffer: []u8) !bool {
    if (prefix.len + ellipsis.len > buffer.len) return false;
    @memcpy(buffer[0..prefix.len], prefix);
    @memcpy(buffer[prefix.len..][0..ellipsis.len], ellipsis);
    return try font.measure(buffer[0 .. prefix.len + ellipsis.len]) <= max_width;
}

// The largest index <= `index` that starts a character (or is the end).
fn boundaryAtOrBefore(text: []const u8, index: usize) usize {
    var position = index;
    while (position > 0 and position < text.len and isContinuation(text[position])) position -= 1;
    return position;
}

fn isContinuation(byte: u8) bool {
    return byte & 0xc0 == 0x80;
}

const test_pixel_size = 16;

test "text that fits is returned untouched" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const font = try Font.open(std.testing.allocator, library, defaults.ui_font_family, test_pixel_size);
    defer font.close();
    var buffer: [buffer_capacity]u8 = undefined;

    const text = "Hello";
    const fitted = try fitText(font, text, 1000, &buffer);
    try std.testing.expectEqual(text.ptr, fitted.ptr);
}

test "long text is cut, ends in an ellipsis and fits" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const font = try Font.open(std.testing.allocator, library, defaults.ui_font_family, test_pixel_size);
    defer font.close();
    var buffer: [buffer_capacity]u8 = undefined;

    const text = "A rather long window title that cannot fit";
    const max_width = try font.measure("A rather long");
    const fitted = try fitText(font, text, max_width, &buffer);
    try std.testing.expect(std.mem.endsWith(u8, fitted, ellipsis));
    try std.testing.expect(try font.measure(fitted) <= max_width);
    try std.testing.expect(fitted.len > ellipsis.len);
}

test "a cut never splits a multi-byte character" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const font = try Font.open(std.testing.allocator, library, defaults.ui_font_family, test_pixel_size);
    defer font.close();
    var buffer: [buffer_capacity]u8 = undefined;

    const text = "\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}\u{e9}";
    const max_width = try font.measure("\u{e9}\u{e9}\u{e9}");
    const fitted = try fitText(font, text, max_width, &buffer);
    try std.testing.expect(std.unicode.utf8ValidateSlice(fitted));
}

test "a width too small for anything leaves only the ellipsis" {
    const library = try font_face.FontLibrary.init();
    defer library.deinit();
    const font = try Font.open(std.testing.allocator, library, defaults.ui_font_family, test_pixel_size);
    defer font.close();
    var buffer: [buffer_capacity]u8 = undefined;

    const fitted = try fitText(font, "Hello world", 1, &buffer);
    try std.testing.expectEqualStrings(ellipsis, fitted);
}
