// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests for `control_centre.zig`: opening and closing, keys, clicks and
//! what the controls ask for.

const std = @import("std");
const schema = @import("../config/schema.zig");
const section_layout = @import("section_layout.zig");
const section_content = @import("sections/section_content.zig");
const panel_data = @import("panel_data.zig");
const control_centre = @import("control_centre.zig");
const Demand = @import("reader_demand.zig").Demand;

const ControlCentre = control_centre.ControlCentre;
const CommandResult = control_centre.CommandResult;
const Request = control_centre.Request;
const Action = control_centre.Action;
const Hit = control_centre.Hit;
const symbols = control_centre.symbols;
const isMovementKey = control_centre.isMovementKey;
const FocusTarget = section_layout.FocusTarget;

const testing = std.testing;

fn enabledCentre(power: bool, settings_command: []const u8) !ControlCentre {
    var centre = ControlCentre{};
    var config = schema.Config{};
    config.controls.enabled = true;
    config.power.enabled = power;
    config.controls.sections = schema.SectionList.of(&.{.header});
    config.controls.settings_command = try schema.Path.of(settings_command);
    centre.sync(&config);
    return centre;
}

test "a disabled centre refuses every command and shows nothing" {
    var centre = ControlCentre{};
    centre.sync(&schema.Config{});
    try testing.expectEqual(CommandResult.disabled, centre.command(.show, .{}));
    try testing.expect(centre.view() == null);
    try testing.expect(!centre.wouldOpen(.toggle));
    try testing.expectEqual(Demand{}, centre.demand());
}

test "toggle opens and closes, and only an open panel demands readers" {
    var centre = try enabledCentre(false, "");
    centre.settings.sections = schema.SectionList.of(&.{ .header, .levels });
    try testing.expect(centre.wouldOpen(.show));
    _ = centre.command(.toggle, .{ .user = try schema.Name.of("ada"), .uptime_seconds = 3600 });
    const shown = centre.view().?;
    try testing.expectEqualStrings("ada", shown.header.user.slice());
    try testing.expectEqualStrings("up 1 h 0 min", shown.header.uptime.slice());
    try testing.expect(centre.demand().audio);
    try testing.expect(centre.showsUptime());
    _ = centre.command(.toggle, .{});
    try testing.expect(centre.view() == null);
    try testing.expectEqual(Demand{}, centre.demand());
}

test "Escape and a click outside close, a click on the panel does not" {
    var centre = try enabledCentre(false, "");
    _ = centre.command(.show, .{});
    try testing.expect(!centre.handlePointer(.{ .press = .panel }).changed);
    try testing.expect(centre.handleKey(symbols.escape, null).changed);
    try testing.expect(!centre.is_open);
    _ = centre.command(.show, .{});
    try testing.expect(centre.handlePointer(.{ .press = .outside }).changed);
    try testing.expect(!centre.is_open);
}

test "Tab walks the header buttons and Enter asks for the power menu" {
    var centre = try enabledCentre(true, "ryoku-settings");
    _ = centre.command(.show, .{});
    try testing.expect(centre.handleKey(symbols.return_key, null).request == null);
    _ = centre.handleKey(symbols.tab, 700);
    try testing.expectEqual(FocusTarget{ .section = .header, .index = 0 }, centre.focus.?);
    _ = centre.handleKey(symbols.tab, 700);
    const outcome = centre.handleKey(symbols.space, 700);
    try testing.expectEqual(@as(?Request, .open_power_menu), outcome.request);
    try testing.expect(!centre.is_open);
}

test "a click on the settings button asks to run the settings command" {
    var centre = try enabledCentre(true, "ryoku-settings");
    _ = centre.command(.show, .{});
    const target = FocusTarget{ .section = .header, .index = 0 };
    const over = Hit{ .control = .{ .target = target } };
    try testing.expect(centre.handlePointer(.{ .hover = over }).changed);
    try testing.expect(!centre.handlePointer(.{ .hover = over }).changed);
    try testing.expectEqual(@as(?Request, .run_settings), centre.handlePointer(.{ .press = over }).request);
}

test "the settings button shows for the settings window without a command" {
    var centre = ControlCentre{};
    var config = schema.Config{};
    config.controls.enabled = true;
    config.controls.sections = schema.SectionList.of(&.{.header});
    centre.sync(&config);
    try testing.expect(!centre.header.settings);
    config.settings.enabled = true;
    centre.sync(&config);
    try testing.expect(centre.header.settings);
}

test "a reload that removes the focused button drops the focus, disabling closes" {
    var centre = try enabledCentre(true, "ryoku-settings");
    _ = centre.command(.show, .{});
    _ = centre.handleKey(symbols.shift_tab, null);
    try testing.expectEqual(@as(u8, 1), centre.focus.?.index);
    var config = schema.Config{};
    config.controls.enabled = true;
    config.controls.sections = schema.SectionList.of(&.{.header});
    config.power.enabled = true;
    centre.sync(&config);
    try testing.expect(centre.focus == null);
    centre.sync(&schema.Config{});
    try testing.expect(!centre.is_open);
}

fn openWith(data: panel_data.Data) !ControlCentre {
    var centre = ControlCentre{};
    var config = schema.Config{};
    config.controls.enabled = true;
    config.controls.sections = schema.SectionList.of(&.{ .toggles, .levels, .connections });
    config.controls.toggles = schema.ToggleList.of(&.{ .wifi, .dnd });
    centre.sync(&config);
    _ = centre.command(.show, .{});
    _ = centre.setData(data);
    return centre;
}

test "a click on a toggle asks for the action and leaves the panel open" {
    var data = panel_data.Data{};
    data.wifi = .{ .available = true, .enabled = true };
    var centre = try openWith(data);
    const wifi_tile = Hit{ .control = .{ .target = .{ .section = .toggles, .index = 0 } } };
    const outcome = centre.handlePointer(.{ .press = wifi_tile });
    try testing.expectEqual(@as(?Action, .{ .set_wifi = false }), outcome.action);
    try testing.expect(centre.is_open);
}

test "a click on a slider sets the value it stands for" {
    var data = panel_data.Data{};
    data.brightness = 40;
    var centre = try openWith(data);
    const slider_hit = Hit{ .control = .{ .target = .{ .section = .levels, .index = 0 }, .percent = 70 } };
    try testing.expectEqual(@as(?Action, .{ .set_brightness = 70 }), centre.handlePointer(.{ .press = slider_hit }).action);
}

test "the arrow keys step the focused slider" {
    var data = panel_data.Data{};
    data.brightness = 40;
    var centre = try openWith(data);
    try testing.expect(centre.handleKey(symbols.right, 700).action == null);
    _ = centre.handleKey(symbols.tab, 700);
    _ = centre.handleKey(symbols.tab, 700);
    _ = centre.handleKey(symbols.tab, 700);
    try testing.expectEqual(@as(?FocusTarget, .{ .section = .levels, .index = 0 }), centre.focus);
    try testing.expectEqual(@as(?Action, .{ .set_brightness = 45 }), centre.handleKey(symbols.right, 700).action);
    try testing.expectEqual(@as(?Action, .{ .set_brightness = 35 }), centre.handleKey(symbols.left, 700).action);
    try testing.expect(isMovementKey(symbols.left));
}

test "the connections row folds its list open and shut, and closing forgets it" {
    var centre = try openWith(.{});
    const row = Hit{ .control = .{ .target = .{ .section = .connections, .index = 0 } } };
    try testing.expect(centre.handlePointer(.{ .press = row }).changed);
    try testing.expectEqual(@as(?section_content.Expanded, .wifi), centre.view().?.expanded);
    _ = centre.handlePointer(.{ .press = row });
    try testing.expect(centre.view().?.expanded == null);
    _ = centre.handlePointer(.{ .press = row });
    _ = centre.command(.hide, .{});
    _ = centre.command(.show, .{});
    try testing.expect(centre.view().?.expanded == null);
}

test "new data redraws only when it changed, and not while closed" {
    var centre = try openWith(.{});
    var data = panel_data.Data{};
    try testing.expect(!centre.setData(data));
    data.brightness = 10;
    try testing.expect(centre.setData(data));
    _ = centre.command(.hide, .{});
    data.brightness = 20;
    try testing.expect(!centre.setData(data));
}
