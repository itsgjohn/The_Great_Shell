// SPDX-License-Identifier: GPL-3.0-or-later
//! Applies the sections of surfaces that sit over the desktop: `[osd]`,
//! `[notifications]`, `[launcher]`, `[power]`, `[lock]`, `[overview]`, `[clipboard]`, and
//! the sections that only have an `enabled` switch so far. Each function returns false for a key the
//! section lacks.

const std = @import("std");
const ini_reader = @import("../ini_reader.zig");
const schema = @import("../schema.zig");
const value_parser = @import("../value_parser.zig");
const apply = @import("../apply.zig");
const test_kit = @import("test_kit.zig");

const Entry = ini_reader.Entry;
const Diagnostic = ini_reader.Diagnostic;
const ValueError = value_parser.ValueError;

/// Applies the only key of a section that so far just turns a surface on or off.
pub fn applySwitch(target: *schema.Switch, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    if (!std.mem.eql(u8, entry.key, "enabled")) return false;
    target.enabled = try value_parser.parseBool(entry.value, diagnostic);
    return true;
}

/// Applies one `[notifications]` key.
pub fn applyNotifications(target: *schema.Notifications, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "corner")) {
        target.corner = try value_parser.parseEnum(schema.NotificationCorner, value, diagnostic);
    } else if (std.mem.eql(u8, key, "timeout_ms")) {
        target.timeout_ms = try value_parser.parseInt(value, schema.min_notification_timeout_ms, schema.max_notification_timeout_ms, diagnostic);
    } else if (std.mem.eql(u8, key, "max_popups")) {
        target.max_popups = try value_parser.parseInt(value, schema.min_notification_popups, schema.max_notification_popups, diagnostic);
    } else if (std.mem.eql(u8, key, "history_size")) {
        target.history_size = try value_parser.parseInt(value, schema.min_notification_history, schema.max_notification_history, diagnostic);
    } else if (std.mem.eql(u8, key, "dnd")) {
        target.dnd = try value_parser.parseBool(value, diagnostic);
    } else return false;
    return true;
}

/// Applies one `[osd]` key.
pub fn applyOsd(target: *schema.Osd, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "timeout_ms")) {
        target.timeout_ms = try value_parser.parseInt(value, schema.min_osd_timeout_ms, schema.max_osd_timeout_ms, diagnostic);
    } else if (std.mem.eql(u8, key, "position")) {
        target.position = try value_parser.parseEnum(schema.OsdPosition, value, diagnostic);
    } else if (std.mem.eql(u8, key, "backlight")) {
        target.backlight = try value_parser.parseName(value, diagnostic);
    } else if (std.mem.eql(u8, key, "backlight_dir")) {
        target.backlight_dir = try value_parser.parsePath(value, diagnostic);
    } else return false;
    return true;
}

/// Applies one `[launcher]` key.
pub fn applyLauncher(target: *schema.Launcher, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "max_results")) {
        target.max_results = try value_parser.parseInt(value, schema.min_launcher_results, schema.max_launcher_results, diagnostic);
    } else if (std.mem.eql(u8, key, "terminal")) {
        target.terminal = try value_parser.parseName(value, diagnostic);
    } else if (std.mem.eql(u8, key, "width")) {
        target.width = try value_parser.parseInt(value, schema.min_launcher_width, schema.max_launcher_width, diagnostic);
    } else return false;
    return true;
}

/// Applies one `[power]` key.
pub fn applyPower(target: *schema.Power, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "confirm")) {
        target.confirm = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "lock_command")) {
        target.lock_command = try value_parser.parsePath(value, diagnostic);
    } else if (std.mem.eql(u8, key, "logout_command")) {
        target.logout_command = try value_parser.parsePath(value, diagnostic);
    } else return false;
    return true;
}

/// Applies one `[lock]` key.
pub fn applyLock(target: *schema.Lock, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "pam_service")) {
        target.pam_service = try value_parser.parseName(value, diagnostic);
    } else if (std.mem.eql(u8, key, "lock_before_suspend")) {
        target.lock_before_suspend = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "pam_config_dir")) {
        target.pam_config_dir = try value_parser.parsePath(value, diagnostic);
    } else return false;
    return true;
}

/// Applies one `[polkit]` key.
pub fn applyPolkit(target: *schema.Polkit, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "helper")) {
        target.helper = try value_parser.parsePath(value, diagnostic);
    } else if (std.mem.eql(u8, key, "helper_socket")) {
        target.helper_socket = try value_parser.parsePath(value, diagnostic);
    } else return false;
    return true;
}

/// Applies one `[overview]` key.
pub fn applyOverview(target: *schema.Overview, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    const value = entry.value;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(value, diagnostic);
    } else if (std.mem.eql(u8, key, "columns")) {
        target.columns = try value_parser.parseInt(value, schema.min_overview_columns, schema.max_overview_columns, diagnostic);
    } else if (std.mem.eql(u8, key, "show_empty")) {
        target.show_empty = try value_parser.parseBool(value, diagnostic);
    } else return false;
    return true;
}

/// Applies one `[clipboard]` key.
pub fn applyClipboard(target: *schema.Clipboard, entry: Entry, diagnostic: *Diagnostic) ValueError!bool {
    const key = entry.key;
    if (std.mem.eql(u8, key, "enabled")) {
        target.enabled = try value_parser.parseBool(entry.value, diagnostic);
    } else if (std.mem.eql(u8, key, "max_entries")) {
        target.max_entries = try value_parser.parseInt(entry.value, schema.min_clipboard_entries, schema.max_clipboard_entries, diagnostic);
    } else if (std.mem.eql(u8, key, "max_entry_bytes")) {
        target.max_entry_bytes = try value_parser.parseInt(entry.value, schema.min_clipboard_entry_bytes, schema.max_clipboard_entry_bytes, diagnostic);
    } else if (std.mem.eql(u8, key, "images")) {
        target.images = try value_parser.parseBool(entry.value, diagnostic);
    } else if (std.mem.eql(u8, key, "persist_starred")) {
        target.persist_starred = try value_parser.parseBool(entry.value, diagnostic);
    } else return false;
    return true;
}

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
    try test_kit.expectRejected("[osd]\nposition = left\n", 2);
    try test_kit.expectRejected("[osd]\ntimeout_ms = 5\n", 2);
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
    try test_kit.expectRejected("[launcher]\nmax_results = 0\n", 2);
    try test_kit.expectRejected("[launcher]\nwidth = 100\n", 2);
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
    try test_kit.expectRejected("[power]\nconfirm = maybe\n", 2);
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
    try test_kit.expectRejected("[lock]\nlock_before_suspend = soon\n", 2);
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
    try test_kit.expectRejected("[notifications]\ncorner = middle\n", 2);
    try test_kit.expectRejected("[notifications]\nmax_popups = 0\n", 2);
    try test_kit.expectRejected("[notifications]\ntimeout_ms = 10\n", 2);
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
    try test_kit.expectRejected("[overview]\ncolumns = 0\n", 2);
    try test_kit.expectRejected("[overview]\ncolumns = 10\n", 2);
    try test_kit.expectRejected("[overview]\nshow_empty = sometimes\n", 2);
}
