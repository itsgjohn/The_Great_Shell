// SPDX-License-Identifier: GPL-3.0-or-later
//! The writes a settings control asks for: from the loaded value and what
//! was pressed, the `section.key = value` (or the key to remove) that the
//! settings source then writes into `shell.conf`. Pure: it reads the config
//! and the catalog and returns the write.

const std = @import("std");
const schema = @import("../config/schema.zig");
const catalog = @import("catalog.zig");
const value_edit = @import("value_edit.zig");
const Part = @import("settings_stops.zig").Part;

const ValueText = value_edit.ValueText;
const Direction = value_edit.Direction;

/// A value to write (or, with `value` null, a key to remove).
pub const Write = struct {
    section: []const u8,
    key: []const u8,
    value: ?ValueText,
};

/// The value of `[section] key` in `config` as file text; empty when it does
/// not fit (no value is that long).
pub fn textOf(config: *const schema.Config, section: []const u8, key: []const u8) ValueText {
    var value = ValueText{};
    var writer = value.writer();
    _ = catalog.valueText(config, section, key, &writer) catch return .{};
    value.len = writer.end;
    return value;
}

/// True for settings edited by typing.
pub fn isTextKind(kind: catalog.Kind) bool {
    return switch (kind) {
        .text, .path, .colour, .name_list => true,
        else => false,
    };
}

/// True for settings edited with `-` / `+` or `<` / `>` buttons.
pub fn isStepper(kind: catalog.Kind) bool {
    return switch (kind) {
        .int, .float, .choice, .role => true,
        else => false,
    };
}

/// Sets `setting` to `value`.
pub fn writeOf(section: []const u8, setting: *const catalog.Setting, value: ValueText) Write {
    return .{ .section = section, .key = setting.key, .value = value };
}

/// Flips the switch `setting` of `section`.
pub fn flipWrite(config: *const schema.Config, section: []const u8, setting: *const catalog.Setting) Write {
    const current = textOf(config, section, setting.key);
    return writeOf(section, setting, ValueText.of(value_edit.flipped(current.slice())) catch unreachable);
}

/// Flips the `enabled` switch of section `index`; null for sections without one.
pub fn sectionSwitchWrite(config: *const schema.Config, index: usize) ?Write {
    const section = &catalog.sections[index];
    const setting = catalog.find(section.name, "enabled") orelse return null;
    return flipWrite(config, section.name, setting);
}

/// Left or Right on the row `part` of `setting`: steps a value, or moves a
/// list item (`down` towards the start). Null when nothing changes.
pub fn stepWrite(config: *const schema.Config, section: []const u8, setting: *const catalog.Setting, part: Part, direction: Direction) ?Write {
    const current = textOf(config, section, setting.key);
    switch (part) {
        .item => |index| return writeOf(section, setting, value_edit.movedItem(current.slice(), index, direction) catch return null),
        .add => return null,
        .value => {},
    }
    const next: ValueText = switch (setting.kind) {
        .toggle => ValueText.of(if (direction == .up) "true" else "false") catch unreachable,
        .int => |range| value_edit.steppedInt(current.slice(), range, direction) catch return null,
        .float => |range| value_edit.steppedFloat(current.slice(), range, direction) catch return null,
        .choice => |values| ValueText.of(value_edit.nextChoice(values, current.slice(), direction)) catch unreachable,
        .role => ValueText.of(value_edit.nextChoice(value_edit.role_names, current.slice(), direction)) catch unreachable,
        else => return null,
    };
    if (std.mem.eql(u8, next.slice(), current.slice())) return null;
    return writeOf(section, setting, next);
}

/// Delete on the row `part`: resets a setting, removes a list item.
pub fn deleteWrite(config: *const schema.Config, section: []const u8, setting: *const catalog.Setting, part: Part) ?Write {
    switch (part) {
        .value => return .{ .section = section, .key = setting.key, .value = null },
        .item => |index| {
            const current = textOf(config, section, setting.key);
            return writeOf(section, setting, value_edit.removedItem(current.slice(), index) catch return null);
        },
        .add => return null,
    }
}

/// Adds module name number `pick` to the list `setting`.
pub fn addWrite(config: *const schema.Config, section: []const u8, setting: *const catalog.Setting, pick: usize) ?Write {
    const names = setting.kind.module_list;
    const current = textOf(config, section, setting.key);
    return writeOf(section, setting, value_edit.addedItem(current.slice(), names[pick % names.len]) catch return null);
}

/// The module name to offer first in a list's add row: the first one the
/// list does not hold yet, else the first.
pub fn firstMissing(config: *const schema.Config, section: []const u8, setting: *const catalog.Setting) usize {
    const names = setting.kind.module_list;
    const current = textOf(config, section, setting.key);
    for (names, 0..) |name, index| {
        if (!listHolds(current.slice(), name)) return index;
    }
    return 0;
}

/// The next name to offer in an add row of `count` names.
pub fn nextPick(pick: usize, count: usize, direction: Direction) usize {
    return switch (direction) {
        .up => (pick + 1) % count,
        .down => (pick + count - 1) % count,
    };
}

fn listHolds(list: []const u8, name: []const u8) bool {
    for (0..value_edit.itemCount(list)) |index| {
        if (std.mem.eql(u8, value_edit.itemAt(list, index).?, name)) return true;
    }
    return false;
}

const testing = std.testing;

test "steps, flips and removals write the next value" {
    const config = schema.Config{};
    const corner = catalog.find("notifications", "corner").?;
    try testing.expectEqualStrings("bottom_left", stepWrite(&config, "notifications", corner, .value, .down).?.value.?.slice());
    const dnd = catalog.find("notifications", "dnd").?;
    try testing.expectEqualStrings("true", flipWrite(&config, "notifications", dnd).value.?.slice());
    try testing.expectEqual(null, stepWrite(&config, "notifications", dnd, .value, .down));
    try testing.expect(deleteWrite(&config, "notifications", dnd, .value).?.value == null);
    const left = catalog.find("bar", "left").?;
    try testing.expectEqualStrings("", deleteWrite(&config, "bar", left, .{ .item = 0 }).?.value.?.slice());
    try testing.expectEqual(null, sectionSwitchWrite(&config, 1));
    try testing.expectEqualStrings("launcher", sectionSwitchWrite(&config, 5).?.section);
}

test "the add row offers a module the list lacks" {
    const config = schema.Config{};
    const left = catalog.find("bar", "left").?;
    // The default left list holds `tags`, the first module name.
    try testing.expectEqual(@as(usize, 1), firstMissing(&config, "bar", left));
    try testing.expectEqualStrings("tags, title", addWrite(&config, "bar", left, 1).?.value.?.slice());
    try testing.expectEqual(@as(usize, 0), nextPick(2, 3, .up));
    try testing.expectEqual(@as(usize, 2), nextPick(0, 3, .down));
}
