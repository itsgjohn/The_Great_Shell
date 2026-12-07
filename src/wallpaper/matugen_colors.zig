// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns the JSON that `matugen image ... --json hex` prints into the shell's
//! own palette file (`colors.json`, camelCase keys, `#rrggbb` values; see
//! `theme_file/colors_reader.zig`). Pure text work: the caller runs matugen
//! and writes the file.
//!
//! matugen prints `{"colors": {"<snake_case role>": {"dark": ..., "default":
//! ..., "light": ...}, ...}, ...}`; `default` already follows the `--mode`
//! the caller asked for, so only that value is used.

const std = @import("std");

const hex_length = 7;
const colors_key = "colors";
const mode_key = "default";

/// Why matugen's output could not be used.
pub const MapError = error{ InvalidJson, NoColors, OutOfMemory };

/// The palette file's text and how many colours it holds.
pub const Palette = struct {
    /// Owned by the caller of `fromMatugen`.
    text: []u8,
    role_count: usize,
};

/// Maps matugen's JSON in `matugen_text` to the palette file's text.
/// `allocator` holds the parse while this runs and the returned text after.
pub fn fromMatugen(allocator: std.mem.Allocator, matugen_text: []const u8) MapError!Palette {
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, matugen_text, .{}) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return error.InvalidJson;
    };
    defer parsed.deinit();
    const colors = objectField(parsed.value, colors_key) orelse return error.NoColors;

    var text: std.Io.Writer.Allocating = .init(allocator);
    errdefer text.deinit();
    var role_count: usize = 0;
    text.writer.writeAll("{\n") catch return error.OutOfMemory;
    var entries = colors.iterator();
    while (entries.next()) |entry| {
        const hex = hexOf(entry.value_ptr.*) orelse continue;
        const separator = if (role_count == 0) "" else ",\n";
        text.writer.print("{s}  \"", .{separator}) catch return error.OutOfMemory;
        writeCamelCase(&text.writer, entry.key_ptr.*) catch return error.OutOfMemory;
        text.writer.print("\": \"{s}\"", .{hex}) catch return error.OutOfMemory;
        role_count += 1;
    }
    if (role_count == 0) return error.NoColors;
    text.writer.writeAll("\n}\n") catch return error.OutOfMemory;
    return .{ .text = try text.toOwnedSlice(), .role_count = role_count };
}

fn objectField(value: std.json.Value, name: []const u8) ?std.json.ObjectMap {
    const object = switch (value) {
        .object => |object| object,
        else => return null,
    };
    const field = object.get(name) orelse return null;
    return switch (field) {
        .object => |inner| inner,
        else => null,
    };
}

// The `#rrggbb` of one role, or null when the entry is not of that shape.
fn hexOf(role: std.json.Value) ?[]const u8 {
    const modes = switch (role) {
        .object => |object| object,
        else => return null,
    };
    const value = modes.get(mode_key) orelse return null;
    const hex = switch (value) {
        .string => |string| string,
        else => return null,
    };
    if (hex.len != hex_length or hex[0] != '#') return null;
    return hex;
}

// `surface_container_high` becomes `surfaceContainerHigh`.
fn writeCamelCase(writer: *std.Io.Writer, snake: []const u8) std.Io.Writer.Error!void {
    var upper_next = false;
    for (snake) |character| {
        if (character == '_') {
            upper_next = true;
            continue;
        }
        const shown = if (upper_next) std.ascii.toUpper(character) else character;
        try writer.writeByte(shown);
        upper_next = false;
    }
}

const sample = @embedFile("testdata/matugen_sample.json");

test "the sample maps to camelCase keys with the default colours" {
    const palette = try fromMatugen(std.testing.allocator, sample);
    defer std.testing.allocator.free(palette.text);
    try std.testing.expectEqual(@as(usize, 5), palette.role_count);
    try std.testing.expect(std.mem.indexOf(u8, palette.text, "\"surfaceContainerHigh\": \"#322826\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, palette.text, "\"onSurface\": \"#f1dfdc\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, palette.text, "\"primary\": \"#ffb4a8\"") != null);
}

test "the result is a palette file the reader accepts" {
    const colors_reader = @import("../theme_file/colors_reader.zig");
    const palette = try fromMatugen(std.testing.allocator, sample);
    defer std.testing.allocator.free(palette.text);
    const overrides = try colors_reader.parse(std.testing.allocator, palette.text);
    try std.testing.expectEqual(palette.role_count, overrides.count());
}

test "output without colours is refused" {
    try std.testing.expectError(error.NoColors, fromMatugen(std.testing.allocator, "{\"mode\": \"dark\"}"));
    try std.testing.expectError(error.NoColors, fromMatugen(std.testing.allocator, "{\"colors\": {\"a\": {\"default\": \"red\"}}}"));
    try std.testing.expectError(error.InvalidJson, fromMatugen(std.testing.allocator, "{\"colors\": "));
}
