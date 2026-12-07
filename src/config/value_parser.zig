// SPDX-License-Identifier: GPL-3.0-or-later
//! Turns the text after `=` into typed values. On failure each parser fills
//! in the diagnostic message and returns `error.InvalidValue`; the caller
//! has already set the diagnostic's line number.

const std = @import("std");
const ini_reader = @import("ini_reader.zig");
const schema = @import("schema.zig");
const theme = @import("../theme.zig");

/// The one error every parser returns; details are in the `Diagnostic`.
pub const ValueError = error{InvalidValue};

/// Records `message` in `diagnostic` and returns the config value error.
pub fn fail(diagnostic: *ini_reader.Diagnostic, message: []const u8) ValueError {
    diagnostic.message = message;
    return error.InvalidValue;
}

/// Parses `true` or `false`.
pub fn parseBool(text: []const u8, diagnostic: *ini_reader.Diagnostic) ValueError!bool {
    if (std.mem.eql(u8, text, "true")) return true;
    if (std.mem.eql(u8, text, "false")) return false;
    return fail(diagnostic, "expected true or false");
}

/// Parses a whole number that lies between `min` and `max` (both allowed).
pub fn parseInt(text: []const u8, min: u32, max: u32, diagnostic: *ini_reader.Diagnostic) ValueError!u32 {
    const number = std.fmt.parseInt(u32, text, 10) catch
        return fail(diagnostic, "expected a whole number");
    if (number < min or number > max) return fail(diagnostic, "number is out of range");
    return number;
}

/// Parses a decimal number such as `1.5` that lies between `min` and `max`
/// (both allowed).
pub fn parseDecimal(text: []const u8, min: f32, max: f32, diagnostic: *ini_reader.Diagnostic) ValueError!f32 {
    const number = std.fmt.parseFloat(f32, text) catch
        return fail(diagnostic, "expected a number like 1.5");
    // NaN fails both comparisons, so it is caught by asking the positive way.
    if (!(number >= min and number <= max)) return fail(diagnostic, "number is out of range");
    return number;
}

/// Parses a colour written as `#rrggbb`.
pub fn parseColour(text: []const u8, diagnostic: *ini_reader.Diagnostic) ValueError!theme.Rgb {
    return theme.Rgb.parseHex(text) orelse fail(diagnostic, "expected a colour like #rrggbb");
}

/// The message for a name that is not one of a choice's names.
pub const not_allowed_name = "not one of the allowed names";

/// Parses one of the names of enum `T`.
pub fn parseEnum(comptime T: type, text: []const u8, diagnostic: *ini_reader.Diagnostic) ValueError!T {
    return std.meta.stringToEnum(T, text) orelse fail(diagnostic, not_allowed_name);
}

/// Parses free text such as a font family, up to `schema.max_name_length` bytes.
pub fn parseName(text: []const u8, diagnostic: *ini_reader.Diagnostic) ValueError!schema.Name {
    return schema.Name.of(text) catch fail(diagnostic, "name is too long");
}

/// Parses a file path, up to `schema.max_path_length` bytes.
pub fn parsePath(text: []const u8, diagnostic: *ini_reader.Diagnostic) ValueError!schema.Path {
    return schema.Path.of(text) catch fail(diagnostic, "path is too long");
}

/// Parses a comma separated list of bar module names.
pub fn parseModuleList(text: []const u8, diagnostic: *ini_reader.Diagnostic) ValueError!schema.ModuleList {
    var list = schema.ModuleList{};
    var items = ini_reader.splitList(text);
    while (items.next()) |name| {
        const module = std.meta.stringToEnum(schema.BarModule, name) orelse
            return fail(diagnostic, "unknown bar module name");
        list.append(module) catch return fail(diagnostic, "too many bar modules in one list");
    }
    return list;
}

test "bool accepts only true and false" {
    var diagnostic = ini_reader.Diagnostic{};
    try std.testing.expect(try parseBool("true", &diagnostic));
    try std.testing.expect(!(try parseBool("false", &diagnostic)));
    try std.testing.expectError(error.InvalidValue, parseBool("yes", &diagnostic));
    try std.testing.expectEqualStrings("expected true or false", diagnostic.message);
}

test "int checks the range including both ends" {
    var diagnostic = ini_reader.Diagnostic{};
    try std.testing.expectEqual(@as(u32, 16), try parseInt("16", 16, 128, &diagnostic));
    try std.testing.expectEqual(@as(u32, 128), try parseInt("128", 16, 128, &diagnostic));
    try std.testing.expectError(error.InvalidValue, parseInt("15", 16, 128, &diagnostic));
    try std.testing.expectError(error.InvalidValue, parseInt("129", 16, 128, &diagnostic));
    try std.testing.expectError(error.InvalidValue, parseInt("banana", 16, 128, &diagnostic));
    try std.testing.expectError(error.InvalidValue, parseInt("-4", 16, 128, &diagnostic));
}

test "decimal checks the range and refuses words" {
    var diagnostic = ini_reader.Diagnostic{};
    try std.testing.expectEqual(@as(f32, 1.5), try parseDecimal("1.5", 0.25, 4, &diagnostic));
    try std.testing.expectEqual(@as(f32, 4), try parseDecimal("4", 0.25, 4, &diagnostic));
    try std.testing.expectError(error.InvalidValue, parseDecimal("0.1", 0.25, 4, &diagnostic));
    try std.testing.expectError(error.InvalidValue, parseDecimal("nan", 0.25, 4, &diagnostic));
    try std.testing.expectError(error.InvalidValue, parseDecimal("fast", 0.25, 4, &diagnostic));
}

test "colour and enum parse or fail" {
    var diagnostic = ini_reader.Diagnostic{};
    const colour = try parseColour("#3060a0", &diagnostic);
    try std.testing.expectEqual(@as(u32, 0x3060a0), colour.toXrgb());
    try std.testing.expectError(error.InvalidValue, parseColour("3060a0", &diagnostic));
    try std.testing.expectEqual(schema.BarPosition.bottom, try parseEnum(schema.BarPosition, "bottom", &diagnostic));
    try std.testing.expectError(error.InvalidValue, parseEnum(schema.BarPosition, "left", &diagnostic));
}

test "module lists parse, may be empty, and reject bad items" {
    var diagnostic = ini_reader.Diagnostic{};
    const list = try parseModuleList("tags, title ,clock", &diagnostic);
    try std.testing.expectEqualSlices(schema.BarModule, &.{ .tags, .title, .clock }, list.slice());
    try std.testing.expectEqual(@as(usize, 0), (try parseModuleList("", &diagnostic)).len);
    try std.testing.expectError(error.InvalidValue, parseModuleList("tags, bogus", &diagnostic));
    const nine = "tags,tags,tags,tags,tags,tags,tags,tags,tags";
    try std.testing.expectError(error.InvalidValue, parseModuleList(nine, &diagnostic));
    try std.testing.expectEqualStrings("too many bar modules in one list", diagnostic.message);
}

test "names keep their text and reject overlong ones" {
    var diagnostic = ini_reader.Diagnostic{};
    const name = try parseName("Material Icons", &diagnostic);
    try std.testing.expectEqualStrings("Material Icons", name.slice());
    const too_long: [schema.max_name_length + 1]u8 = @splat('x');
    try std.testing.expectError(error.InvalidValue, parseName(&too_long, &diagnostic));
    try std.testing.expectEqualStrings("name is too long", diagnostic.message);
}

test "paths keep their text and reject overlong ones" {
    var diagnostic = ini_reader.Diagnostic{};
    const path = try parsePath("/tmp/colors.json", &diagnostic);
    try std.testing.expectEqualStrings("/tmp/colors.json", path.slice());
    const too_long: [schema.max_path_length + 1]u8 = @splat('x');
    try std.testing.expectError(error.InvalidValue, parsePath(&too_long, &diagnostic));
}
