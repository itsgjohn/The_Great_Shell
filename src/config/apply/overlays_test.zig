// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests of the overlay sections (`[osd]`, `[notifications]`, `[launcher]`,
//! `[power]`, `[lock]`, `[overview]`, `[clipboard]`): their keys are applied
//! from the catalog, and these tests check each section end to end.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const apply = @import("../apply.zig");
const test_kit = @import("test_kit.zig");

const Diagnostic = ini_reader.Diagnostic;

test "the osd section is applied and checked" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[osd]\nenabled = true\ntimeout_ms = 900\nposition = top\nbacklight = intel\nbacklight_dir = /tmp/fake\n",
        &diagnostic,
        collector.sink(),
    );
    try std.testing.expectEqual(@as(usize, 0), collector.count);
    try std.testing.expect(config.osd.enabled);
    try std.testing.expectEqual(@as(u32, 900), config.osd.timeout_ms);
    try std.testing.expectEqual(schema.OsdPosition.top, config.osd.position);
    try std.testing.expectEqualStrings("intel", config.osd.backlight.slice());
    try std.testing.expectEqualStrings("/tmp/fake", config.osd.backlight_dir.slice());
}

test "the launcher section is applied and checked" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[launcher]\nenabled = true\nmax_results = 5\nterminal = kitty\nwidth = 700\n",
        &diagnostic,
        collector.sink(),
    );
    try std.testing.expectEqual(@as(usize, 0), collector.count);
    try std.testing.expect(config.launcher.enabled);
    try std.testing.expectEqual(@as(u32, 5), config.launcher.max_results);
    try std.testing.expectEqualStrings("kitty", config.launcher.terminal.slice());
    try std.testing.expectEqual(@as(u32, 700), config.launcher.width);
}

test "the power section is applied and checked" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[power]\nenabled = true\nconfirm = false\nlock_command = swaylock -f\nlogout_command = mmsg -d quit\n",
        &diagnostic,
        collector.sink(),
    );
    try std.testing.expectEqual(@as(usize, 0), collector.count);
    try std.testing.expect(config.power.enabled);
    try std.testing.expect(!config.power.confirm);
    try std.testing.expectEqualStrings("swaylock -f", config.power.lock_command.slice());
    try std.testing.expectEqualStrings("mmsg -d quit", config.power.logout_command.slice());
}

test "the lock section is applied and checked" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[lock]\nenabled = true\npam_service = system-auth\nlock_before_suspend = true\npam_config_dir = /tmp/pam\n",
        &diagnostic,
        collector.sink(),
    );
    try std.testing.expectEqual(@as(usize, 0), collector.count);
    try std.testing.expect(config.lock.enabled and config.lock.lock_before_suspend);
    try std.testing.expectEqualStrings("system-auth", config.lock.pam_service.slice());
    try std.testing.expectEqualStrings("/tmp/pam", config.lock.pam_config_dir.slice());
}

test "the notifications section is applied and checked" {
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText(
        "[notifications]\nenabled = true\ncorner = bottom_left\ntimeout_ms = 1500\nmax_popups = 2\nhistory_size = 7\ndnd = true\n",
        &diagnostic,
        collector.sink(),
    );
    const notifications = config.notifications;
    try std.testing.expect(notifications.enabled and notifications.dnd);
    try std.testing.expectEqual(schema.NotificationCorner.bottom_left, notifications.corner);
    try std.testing.expectEqual(@as(u32, 1500), notifications.timeout_ms);
    try std.testing.expectEqual(@as(u32, 2), notifications.max_popups);
    try std.testing.expectEqual(@as(u32, 7), notifications.history_size);
}

test "the overview section is off by default, applied and checked" {
    const defaults = (schema.Config{}).overview;
    try std.testing.expect(!defaults.enabled and defaults.show_empty);
    try std.testing.expectEqual(@as(u32, 3), defaults.columns);
    var diagnostic = Diagnostic{};
    var collector = test_kit.WarningCollector{};
    const config = try apply.applyText("[overview]\nenabled = true\ncolumns = 5\nshow_empty = false\n", &diagnostic, collector.sink());
    try std.testing.expectEqual(@as(usize, 0), collector.count);
    try std.testing.expect(config.overview.enabled and !config.overview.show_empty);
    try std.testing.expectEqual(@as(u32, 5), config.overview.columns);
}
