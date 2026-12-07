// SPDX-License-Identifier: GPL-3.0-or-later
//! Keeps the settings catalog and the config schema in step: every schema
//! field has a catalog entry, every entry is a real key whose default (and
//! range ends and choices) the loader accepts, so the settings window can
//! never offer a value the shell would reject.

const std = @import("std");
const catalog = @import("catalog.zig");
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const apply = @import("../config/apply.zig");
const config_writer = @import("../config/config_writer.zig");
const ini_reader = @import("../config/ini_reader.zig");

const testing = std.testing;

/// Room for one value written as text (the longest is a path).
const max_value_bytes = 512;

test "every schema section and field has a catalog entry" {
    const section_names = @typeInfo(schema.Config).@"struct".field_names;
    try testing.expectEqual(section_names.len, catalog.sections.len);
    inline for (section_names) |section_name| {
        const section = catalog.findSection(section_name) orelse {
            std.debug.print("no catalog section for [{s}]\n", .{section_name});
            return error.MissingSection;
        };
        const Fields = @FieldType(schema.Config, section_name);
        inline for (@typeInfo(Fields).@"struct".field_names) |field_name| {
            if (comptime catalog.isHiddenField(Fields, field_name)) continue;
            try expectListed(section, field_name);
        }
    }
    const themes = catalog.findSection("theme").?;
    inline for (@typeInfo(theme.Palette).@"struct".field_names) |role| try expectListed(themes, role);
}

fn expectListed(section: *const catalog.Section, key: []const u8) !void {
    if (catalog.find(section.name, key) != null) return;
    std.debug.print("no catalog entry for [{s}] {s}\n", .{ section.name, key });
    return error.MissingSetting;
}

test "no key is listed twice" {
    for (catalog.sections) |section| {
        for (section.settings, 0..) |setting, index| {
            for (section.settings[index + 1 ..]) |other| {
                try testing.expect(!std.mem.eql(u8, setting.key, other.key));
            }
        }
    }
}

test "every default is a real key the loader accepts and reads back the same" {
    const defaults = schema.Config{};
    for (catalog.sections) |section| {
        for (section.settings) |setting| {
            var buffer: [max_value_bytes]u8 = undefined;
            const text = try valueOf(&defaults, section.name, setting.key, &buffer);
            try expectAccepted(section.name, setting.key, text);
        }
    }
}

test "range ends and choices match what the loader accepts" {
    for (catalog.sections) |section| {
        for (section.settings) |setting| try expectKindMatches(section.name, setting);
    }
}

test "every target has the same tag as its kind" {
    for (catalog.sections) |section| {
        for (section.settings) |setting| {
            if (setting.target == .none) continue;
            if (std.mem.eql(u8, @tagName(setting.target), @tagName(setting.kind))) continue;
            std.debug.print("[{s}] {s}: target {s} but kind {s}\n", .{ section.name, setting.key, @tagName(setting.target), @tagName(setting.kind) });
            return error.TargetKindMismatch;
        }
    }
}

fn expectKindMatches(section: []const u8, setting: catalog.Setting) !void {
    var buffer: [64]u8 = undefined;
    switch (setting.kind) {
        .int => |range| {
            try expectAccepted(section, setting.key, try std.fmt.bufPrint(&buffer, "{d}", .{range.min}));
            try expectAccepted(section, setting.key, try std.fmt.bufPrint(&buffer, "{d}", .{range.max}));
            try expectRefused(section, setting.key, try std.fmt.bufPrint(&buffer, "{d}", .{range.max + 1}));
            if (range.min > 0) try expectRefused(section, setting.key, try std.fmt.bufPrint(&buffer, "{d}", .{range.min - 1}));
            try testing.expect(range.step > 0 and range.step <= range.max - range.min);
        },
        .float => |range| {
            try expectAccepted(section, setting.key, try std.fmt.bufPrint(&buffer, "{d}", .{range.min}));
            try expectAccepted(section, setting.key, try std.fmt.bufPrint(&buffer, "{d}", .{range.max}));
            try expectRefused(section, setting.key, try std.fmt.bufPrint(&buffer, "{d}", .{range.max + range.step}));
        },
        .choice => |names| for (names) |name| try expectAccepted(section, setting.key, name),
        .module_list => |names| for (names) |name| try expectAccepted(section, setting.key, name),
        .toggle => {
            try expectAccepted(section, setting.key, "true");
            try expectAccepted(section, setting.key, "false");
        },
        .role => try expectAccepted(section, setting.key, "primary"),
        .colour => try expectAccepted(section, setting.key, "#102030"),
        .text, .path, .name_list => try expectAccepted(section, setting.key, "x"),
    }
}

// Fails unless the loader accepts `[section] key = text` without a warning.
fn expectAccepted(section: []const u8, key: []const u8, text: []const u8) !void {
    var diagnostic = ini_reader.Diagnostic{};
    config_writer.checkValue(section, key, text, &diagnostic) catch {
        std.debug.print("[{s}] {s} = {s} refused: {s}\n", .{ section, key, text, diagnostic.message });
        return error.ValueRefused;
    };
}

fn expectRefused(section: []const u8, key: []const u8, text: []const u8) !void {
    var diagnostic = ini_reader.Diagnostic{};
    try testing.expectError(error.Refused, config_writer.checkValue(section, key, text, &diagnostic));
}

fn valueOf(config: *const schema.Config, section: []const u8, key: []const u8, buffer: []u8) ![]const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    if (!try catalog.valueText(config, section, key, &writer)) {
        std.debug.print("catalog lists [{s}] {s}, the schema has no such field\n", .{ section, key });
        return error.UnknownField;
    }
    return writer.buffered();
}

test "a default written to a file loads back to the same value" {
    const defaults = schema.Config{};
    for (catalog.sections) |section| {
        for (section.settings) |setting| {
            var default_buffer: [max_value_bytes]u8 = undefined;
            const default_text = try valueOf(&defaults, section.name, setting.key, &default_buffer);
            var file_buffer: [max_value_bytes * 2]u8 = undefined;
            const file_text = try std.fmt.bufPrint(&file_buffer, "[{s}]\n{s} = {s}\n", .{ section.name, setting.key, default_text });
            const loaded = try loadText(file_text);
            var loaded_buffer: [max_value_bytes]u8 = undefined;
            try testing.expectEqualStrings(default_text, try valueOf(&loaded, section.name, setting.key, &loaded_buffer));
        }
    }
}

fn loadText(text: []const u8) !schema.Config {
    var diagnostic = ini_reader.Diagnostic{};
    var ignored: u8 = 0;
    const sink = apply.WarningSink{ .context = &ignored, .report = ignoreWarning };
    return apply.applyText(text, &diagnostic, sink);
}

// The check above already refuses warnings; here only the value matters.
fn ignoreWarning(context: *anyopaque, warning: apply.Warning) void {
    _ = context;
    _ = warning;
}
