// SPDX-License-Identifier: GPL-3.0-or-later
//! The config sections of the surfaces that sit over the desktop:
//! `[notifications]`, `[osd]`, `[launcher]`, `[power]`, `[lock]`,
//! `[overview]` and `[clipboard]`. All are off by default.

const std = @import("std");
const common = @import("common.zig");

const Name = common.Name;
const Path = common.Path;

/// Limits of the `[clipboard]` numbers: unstarred entries kept, and bytes
/// of one entry (larger selections are skipped).
pub const min_clipboard_entries = 1;
pub const max_clipboard_entries = 1000;
pub const min_clipboard_entry_bytes = 1024;
pub const max_clipboard_entry_bytes = 64 * 1024 * 1024;

/// Limits of the `[notifications]` numbers.
pub const min_notification_timeout_ms = 500;
pub const max_notification_timeout_ms = 120_000;
pub const min_notification_popups = 1;
pub const max_notification_popups = 10;
pub const min_notification_history = 1;
pub const max_notification_history = 500;

/// Limits of the `[launcher]` numbers.
pub const min_launcher_results = 1;
pub const max_launcher_results = 20;
pub const min_launcher_width = 240;
pub const max_launcher_width = 1600;

/// Limits of `[osd] timeout_ms`.
pub const min_osd_timeout_ms = 200;
pub const max_osd_timeout_ms = 10_000;

/// Limits of `[overview] columns`; the grid holds the nine tags.
pub const min_overview_columns = 1;
pub const max_overview_columns = 9;

/// Which screen corner notification popups stack in.
pub const NotificationCorner = enum { top_right, top_left, bottom_right, bottom_left };

/// The notification server. Off by default: then no bus name is claimed.
pub const Notifications = struct {
    enabled: bool = false,
    corner: NotificationCorner = .top_right,
    /// How long a popup stays when the sender does not say.
    timeout_ms: u32 = 5000,
    /// Most popups shown at once.
    max_popups: u32 = 4,
    /// Most notifications kept in the history.
    history_size: u32 = 50,
    /// Do Not Disturb: no popups, history still kept.
    dnd: bool = false,
};

/// Where the on-screen display sits.
pub const OsdPosition = enum { bottom, top, center };

/// The volume and brightness on-screen display. Off by default: then nothing
/// is watched or drawn for it.
pub const Osd = struct {
    enabled: bool = false,
    /// How long it stays after the last change.
    timeout_ms: u32 = 1500,
    position: OsdPosition = .bottom,
    /// The backlight to follow; empty means the first one in `backlight_dir`.
    backlight: Name = .{},
    /// Where backlights are listed; a check points it at a fake folder.
    backlight_dir: Path = Path.of("/sys/class/backlight") catch unreachable,
};

/// The app launcher. Off by default: then no index is built and no keyboard
/// is opened.
pub const Launcher = struct {
    enabled: bool = false,
    /// Most result rows shown.
    max_results: u32 = 8,
    /// Program that runs apps whose desktop file says `Terminal=true`.
    terminal: Name = Name.of("foot") catch unreachable,
    /// Panel width in pixels.
    width: u32 = 560,
};

/// The session menu (lock, suspend, log out, restart, shut down). Off by
/// default: then nothing is created and `power` commands reply `disabled`.
pub const Power = struct {
    enabled: bool = false,
    /// Ask before log out, restart and shut down.
    confirm: bool = true,
    /// Program (with arguments) that locks the screen, used while `[lock]`
    /// is off; with `[lock]` on, the shell's own lock screen locks.
    lock_command: Path = .{},
    /// Program (with arguments) that ends the session; empty means ask Mango
    /// to quit.
    logout_command: Path = .{},
};

/// The lock screen. Off by default: then nothing is loaded and `lock`
/// replies `disabled`.
pub const Lock = struct {
    enabled: bool = false,
    /// The PAM service that checks the password; `login` is used when
    /// `/etc/pam.d` (or `pam_config_dir`) has no file of this name.
    pam_service: Name = Name.of("ryoku-shell") catch unreachable,
    /// Lock before the power menu's Suspend, and suspend once locked.
    lock_before_suspend: bool = false,
    /// For checks only: a folder of PAM service files used instead of
    /// `/etc/pam.d`. Empty means the system's.
    pam_config_dir: Path = .{},
};

/// The PolicyKit authentication agent. Off by default: then no agent is
/// registered and whatever handles polkit today keeps working.
pub const Polkit = struct {
    enabled: bool = false,
    /// polkit's helper binary, used when its socket does not exist.
    helper: Path = Path.of("/usr/lib/polkit-1/polkit-agent-helper-1") catch unreachable,
    /// The systemd socket that runs the helper on polkit 126 and newer.
    helper_socket: Path = Path.of("/run/polkit/agent-helper.socket") catch unreachable,
};

/// The overview of tags 1-9 and their windows. Off by default: then
/// nothing is created and `overview` commands reply `disabled`.
pub const Overview = struct {
    enabled: bool = false,
    /// Tag cells per grid row.
    columns: u32 = 3,
    /// Draw tags without windows (dimmed) instead of leaving them blank.
    show_empty: bool = true,
};

/// Clipboard history. Off by default: then data-control is not bound and
/// nothing is stored.
pub const Clipboard = struct {
    enabled: bool = false,
    max_entries: u32 = 50,
    max_entry_bytes: u32 = 4 * 1024 * 1024,
    /// Keep PNG images as well as text.
    images: bool = true,
    /// Write starred entries to the state folder so they survive restarts.
    persist_starred: bool = true,
};

test "notifications are off by default" {
    const notifications = Notifications{};
    try std.testing.expect(!notifications.enabled);
    try std.testing.expect(!notifications.dnd);
    try std.testing.expectEqual(NotificationCorner.top_right, notifications.corner);
}

test "the on-screen display is off by default and at the bottom" {
    const osd = Osd{};
    try std.testing.expect(!osd.enabled);
    try std.testing.expectEqual(@as(u32, 1500), osd.timeout_ms);
    try std.testing.expectEqual(OsdPosition.bottom, osd.position);
    try std.testing.expectEqual(@as(usize, 0), osd.backlight.slice().len);
    try std.testing.expectEqualStrings("/sys/class/backlight", osd.backlight_dir.slice());
}

test "the power menu is off by default and asks first" {
    const power = Power{};
    try std.testing.expect(!power.enabled);
    try std.testing.expect(power.confirm);
    try std.testing.expectEqual(@as(usize, 0), power.lock_command.slice().len);
}

test "the lock screen is off by default with its own PAM service" {
    const polkit = Polkit{};
    try std.testing.expect(!polkit.enabled);
    try std.testing.expectEqualStrings("/usr/lib/polkit-1/polkit-agent-helper-1", polkit.helper.slice());
    try std.testing.expectEqualStrings("/run/polkit/agent-helper.socket", polkit.helper_socket.slice());
    const lock = Lock{};
    try std.testing.expect(!lock.enabled);
    try std.testing.expect(!lock.lock_before_suspend);
    try std.testing.expectEqualStrings("ryoku-shell", lock.pam_service.slice());
    try std.testing.expectEqual(@as(usize, 0), lock.pam_config_dir.slice().len);
}

test "the launcher is off by default with a terminal and a width" {
    const launcher = Launcher{};
    try std.testing.expect(!launcher.enabled);
    try std.testing.expectEqual(@as(u32, 8), launcher.max_results);
    try std.testing.expectEqualStrings("foot", launcher.terminal.slice());
    try std.testing.expectEqual(@as(u32, 560), launcher.width);
}
