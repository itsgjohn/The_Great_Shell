// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests for `settings_window.zig`: opening, the focus model, the writes a
//! key or click asks for, text editing and scrolling.

const std = @import("std");
const schema = @import("../config/schema.zig");
const catalog = @import("catalog.zig");
const settings_window = @import("settings_window.zig");
const settings_layout = @import("settings_layout.zig");
const keys = @import("settings_keys.zig");

const SettingsWindow = settings_window.SettingsWindow;
const symbols = keys.symbols;
const testing = std.testing;

/// Roomy enough that nothing needs scrolling unless a test wants it.
const tall = settings_window.Heights{ .sections = 2000, .rows = 2000 };

fn quiet() std.log.Level {
    const saved = testing.log_level;
    testing.log_level = .err;
    return saved;
}

fn openWindow(config: *const schema.Config, section: []const u8) !SettingsWindow {
    var window = SettingsWindow{};
    window.sync(config);
    try testing.expectEqual(settings_window.CommandResult.done, window.command(.show, section));
    return window;
}

fn press(window: *SettingsWindow, symbol: u32) settings_window.Outcome {
    return window.handleKey(.{ .symbol = symbol }, tall);
}

fn enabledConfig() schema.Config {
    var config = schema.Config{};
    config.settings.enabled = true;
    return config;
}

fn expectWrite(outcome: settings_window.Outcome, section: []const u8, key: []const u8, value: ?[]const u8) !void {
    const write = outcome.write orelse return error.NoWrite;
    try testing.expectEqualStrings(section, write.section);
    try testing.expectEqualStrings(key, write.key);
    if (value) |expected| {
        try testing.expectEqualStrings(expected, write.value.?.slice());
    } else {
        try testing.expect(write.value == null);
    }
}

test "a disabled window refuses commands and an unknown page is refused" {
    const saved = quiet();
    defer testing.log_level = saved;
    var window = SettingsWindow{};
    window.sync(&schema.Config{});
    try testing.expectEqual(settings_window.CommandResult.disabled, window.command(.show, null));
    try testing.expect(window.view() == null);
    const config = enabledConfig();
    window.sync(&config);
    try testing.expectEqual(settings_window.CommandResult.unknown_section, window.command(.show, "mystery"));
    try testing.expectEqual(settings_window.CommandResult.done, window.command(.toggle, "osd"));
    try testing.expectEqualStrings("osd", window.currentSection().name);
    _ = window.command(.toggle, null);
    try testing.expect(window.view() == null);
}

test "the section list moves with Up and Down and Tab enters the page" {
    const saved = quiet();
    defer testing.log_level = saved;
    const config = enabledConfig();
    var window = try openWindow(&config, "bar");
    _ = press(&window, symbols.down);
    try testing.expectEqualStrings("clock", window.currentSection().name);
    _ = press(&window, symbols.up);
    _ = press(&window, symbols.up);
    try testing.expectEqualStrings("bar", window.currentSection().name);
    _ = press(&window, symbols.tab);
    try testing.expectEqual(settings_window.Pane.rows, window.pane);
    _ = window.handleKey(.{ .symbol = symbols.left_tab, .shift = true }, tall);
    try testing.expectEqual(settings_window.Pane.sections, window.pane);
    _ = press(&window, symbols.escape);
    try testing.expect(!window.is_open);
}

test "Space on a section flips its quick switch" {
    const saved = quiet();
    defer testing.log_level = saved;
    const config = enabledConfig();
    var window = try openWindow(&config, "launcher");
    try expectWrite(window.handleKey(.{ .symbol = symbols.space, .text = " " }, tall), "launcher", "enabled", "true");
    _ = press(&window, symbols.up);
    try testing.expect(window.handleKey(.{ .symbol = symbols.space, .text = " " }, tall).write == null or
        catalog.find(window.currentSection().name, "enabled") != null);
}

test "switches, numbers and choices write the next value" {
    const saved = quiet();
    defer testing.log_level = saved;
    const config = enabledConfig();
    var window = try openWindow(&config, "osd");
    _ = press(&window, symbols.tab);
    try expectWrite(press(&window, symbols.return_key), "osd", "enabled", "true");
    _ = press(&window, symbols.tab);
    try expectWrite(press(&window, symbols.right), "osd", "timeout_ms", "1600");
    _ = press(&window, symbols.tab);
    try expectWrite(press(&window, symbols.right), "osd", "position", "top");
    try expectWrite(press(&window, symbols.delete), "osd", "position", null);
}

test "a module list moves, removes and adds items" {
    const saved = quiet();
    defer testing.log_level = saved;
    var config = enabledConfig();
    config.bar.left = schema.ModuleList.of(&.{ .tags, .title });
    var window = try openWindow(&config, "bar");
    _ = press(&window, symbols.tab);
    // enabled, position, height, left, then left's first item.
    for (0..4) |_| _ = press(&window, symbols.tab);
    try testing.expectEqual(@as(usize, 0), window.stops.items[window.focus].part.item);
    try expectWrite(press(&window, symbols.right), "bar", "left", "title, tags");
    try expectWrite(press(&window, symbols.delete), "bar", "left", "title");
    _ = press(&window, symbols.tab);
    _ = press(&window, symbols.tab);
    try testing.expect(window.stops.items[window.focus].part == .add);
    _ = press(&window, symbols.right);
    // The add row starts on clock, the first module the list lacks.
    try expectWrite(press(&window, symbols.return_key), "bar", "left", "tags, title, tray");
}

test "typing edits a text field and Enter commits it, Escape cancels" {
    const saved = quiet();
    defer testing.log_level = saved;
    const config = enabledConfig();
    var window = try openWindow(&config, "screenshot");
    _ = press(&window, symbols.tab);
    _ = press(&window, symbols.tab);
    try testing.expectEqualStrings("directory", window.currentSection().settings[window.stops.items[window.focus].setting].key);
    _ = press(&window, symbols.return_key);
    try testing.expect(window.edit != null);
    _ = press(&window, symbols.escape);
    // Ctrl+U starts typing into an empty field.
    _ = window.handleKey(.{ .symbol = symbols.letter_u, .text = "u", .ctrl = true }, tall);
    try testing.expectEqual(@as(usize, 0), window.edit.?.text.len);
    for ("~/s") |letter| _ = window.handleKey(.{ .symbol = letter, .text = &.{letter} }, tall);
    _ = press(&window, symbols.backspace);
    try expectWrite(press(&window, symbols.return_key), "screenshot", "directory", "~/");
    try testing.expect(window.edit == null);
    // A refused value opens the field again with what was typed.
    window.setWriteResult("bad path");
    try testing.expectEqualStrings("~/", window.edit.?.text.slice());
    _ = press(&window, symbols.escape);
    _ = window.handleKey(.{ .symbol = 0x61, .text = "a" }, tall);
    try testing.expect(window.edit != null);
    _ = press(&window, symbols.escape);
    try testing.expect(window.edit == null and window.is_open);
}

test "clicks pick sections, flip switches and press row buttons" {
    const saved = quiet();
    defer testing.log_level = saved;
    const config = enabledConfig();
    var window = try openWindow(&config, "bar");
    _ = window.handlePointer(.{ .press = .{ .section = 6 } }, tall);
    try testing.expectEqualStrings("notifications", window.currentSection().name);
    try expectWrite(window.handlePointer(.{ .press = .{ .section_switch = 5 } }, tall), "launcher", "enabled", "true");
    const reset = window.handlePointer(.{ .press = .{ .row = .{ .stop = 1, .part = .reset } } }, tall);
    try expectWrite(reset, "notifications", "corner", null);
    const next_corner = window.handlePointer(.{ .press = .{ .row = .{ .stop = 1, .part = .increase } } }, tall);
    try expectWrite(next_corner, "notifications", "corner", "top_left");
    try testing.expect(window.handlePointer(.{ .hover = .window }, tall).changed);
    try testing.expect(!window.handlePointer(.{ .hover = .window }, tall).changed);
    _ = window.handlePointer(.{ .press = .outside }, tall);
    try testing.expect(!window.is_open);
}

test "the focus stays in view and the wheel scrolls within the content" {
    const saved = quiet();
    defer testing.log_level = saved;
    const config = enabledConfig();
    var window = try openWindow(&config, "theme");
    const short = settings_window.Heights{ .sections = 100, .rows = 200 };
    _ = window.handleKey(.{ .symbol = symbols.tab }, short);
    for (0..10) |_| _ = window.handleKey(.{ .symbol = symbols.tab }, short);
    const focus_top = settings_layout.rowTop(window.stops.slice(), window.focus);
    try testing.expect(window.scroll.rows <= focus_top);
    try testing.expect(window.scroll.rows + short.rows >= focus_top + settings_layout.value_row_height);
    try testing.expect(window.scroll.sections > 0);
    const before = window.scroll.rows;
    try testing.expect(window.handlePointer(.{ .scroll = .{ .hit = .window, .amount = -1000 } }, short).changed);
    try testing.expect(window.scroll.rows < before);
    try testing.expectEqual(@as(u32, 0), window.scroll.rows);
    try testing.expect(!window.handlePointer(.{ .scroll = .{ .hit = .window, .amount = -10 } }, short).changed);
}

test "a refused write shows its reason until the next one" {
    const saved = quiet();
    defer testing.log_level = saved;
    const config = enabledConfig();
    var window = try openWindow(&config, "bar");
    window.setWriteResult("number is out of range");
    try testing.expectEqualStrings("number is out of range", window.view().?.message.slice());
    try testing.expect(window.edit == null);
    window.setWriteResult(null);
    try testing.expectEqualStrings("", window.view().?.message.slice());
}
