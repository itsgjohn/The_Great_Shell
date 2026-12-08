// SPDX-License-Identifier: GPL-3.0-or-later
//! Where the simple keys of the overlay sections (launcher, notifications, osd, power, lock, overview, clipboard, polkit, keyring, settings) live in a `Config`; see `catalog_targets.zig`.

const std = @import("std");
const schema = @import("../../config/schema.zig");
const catalog_targets = @import("../catalog_targets.zig");

const Config = schema.Config;
const choiceSetter = catalog_targets.choiceSetter;

/// `[launcher] enabled`.
pub fn launcherEnabled(config: *Config) *bool {
    return &config.launcher.enabled;
}

/// `[launcher] max_results`.
pub fn launcherMaxResults(config: *Config) *u32 {
    return &config.launcher.max_results;
}

/// `[launcher] terminal`.
pub fn launcherTerminal(config: *Config) *schema.Name {
    return &config.launcher.terminal;
}

/// `[launcher] width`.
pub fn launcherWidth(config: *Config) *u32 {
    return &config.launcher.width;
}

/// `[notifications] enabled`.
pub fn notificationsEnabled(config: *Config) *bool {
    return &config.notifications.enabled;
}

fn notificationsCornerField(config: *Config) *schema.NotificationCorner {
    return &config.notifications.corner;
}

/// `[notifications] corner`.
pub const notificationsCorner = choiceSetter(schema.NotificationCorner, notificationsCornerField);

/// `[notifications] timeout_ms`.
pub fn notificationsTimeoutMs(config: *Config) *u32 {
    return &config.notifications.timeout_ms;
}

/// `[notifications] max_popups`.
pub fn notificationsMaxPopups(config: *Config) *u32 {
    return &config.notifications.max_popups;
}

/// `[notifications] history_size`.
pub fn notificationsHistorySize(config: *Config) *u32 {
    return &config.notifications.history_size;
}

/// `[notifications] dnd`.
pub fn notificationsDnd(config: *Config) *bool {
    return &config.notifications.dnd;
}

/// `[osd] enabled`.
pub fn osdEnabled(config: *Config) *bool {
    return &config.osd.enabled;
}

/// `[osd] timeout_ms`.
pub fn osdTimeoutMs(config: *Config) *u32 {
    return &config.osd.timeout_ms;
}

fn osdPositionField(config: *Config) *schema.OsdPosition {
    return &config.osd.position;
}

/// `[osd] position`.
pub const osdPosition = choiceSetter(schema.OsdPosition, osdPositionField);

/// `[osd] backlight`.
pub fn osdBacklight(config: *Config) *schema.Name {
    return &config.osd.backlight;
}

/// `[osd] backlight_dir`.
pub fn osdBacklightDir(config: *Config) *schema.Path {
    return &config.osd.backlight_dir;
}

/// `[power] enabled`.
pub fn powerEnabled(config: *Config) *bool {
    return &config.power.enabled;
}

/// `[power] confirm`.
pub fn powerConfirm(config: *Config) *bool {
    return &config.power.confirm;
}

/// `[power] lock_command`.
pub fn powerLockCommand(config: *Config) *schema.Path {
    return &config.power.lock_command;
}

/// `[power] logout_command`.
pub fn powerLogoutCommand(config: *Config) *schema.Path {
    return &config.power.logout_command;
}

/// `[lock] enabled`.
pub fn lockEnabled(config: *Config) *bool {
    return &config.lock.enabled;
}

/// `[lock] pam_service`.
pub fn lockPamService(config: *Config) *schema.Name {
    return &config.lock.pam_service;
}

/// `[lock] lock_before_suspend`.
pub fn lockLockBeforeSuspend(config: *Config) *bool {
    return &config.lock.lock_before_suspend;
}

/// `[lock] pam_config_dir`.
pub fn lockPamConfigDir(config: *Config) *schema.Path {
    return &config.lock.pam_config_dir;
}

/// `[overview] enabled`.
pub fn overviewEnabled(config: *Config) *bool {
    return &config.overview.enabled;
}

/// `[overview] columns`.
pub fn overviewColumns(config: *Config) *u32 {
    return &config.overview.columns;
}

/// `[overview] show_empty`.
pub fn overviewShowEmpty(config: *Config) *bool {
    return &config.overview.show_empty;
}

/// `[clipboard] enabled`.
pub fn clipboardEnabled(config: *Config) *bool {
    return &config.clipboard.enabled;
}

/// `[clipboard] max_entries`.
pub fn clipboardMaxEntries(config: *Config) *u32 {
    return &config.clipboard.max_entries;
}

/// `[clipboard] max_entry_bytes`.
pub fn clipboardMaxEntryBytes(config: *Config) *u32 {
    return &config.clipboard.max_entry_bytes;
}

/// `[clipboard] images`.
pub fn clipboardImages(config: *Config) *bool {
    return &config.clipboard.images;
}

/// `[clipboard] persist_starred`.
pub fn clipboardPersistStarred(config: *Config) *bool {
    return &config.clipboard.persist_starred;
}

/// `[polkit] enabled`.
pub fn polkitEnabled(config: *Config) *bool {
    return &config.polkit.enabled;
}

/// `[polkit] helper`.
pub fn polkitHelper(config: *Config) *schema.Path {
    return &config.polkit.helper;
}

/// `[polkit] helper_socket`.
pub fn polkitHelperSocket(config: *Config) *schema.Path {
    return &config.polkit.helper_socket;
}

/// `[keyring] enabled`.
pub fn keyringEnabled(config: *Config) *bool {
    return &config.keyring.enabled;
}

/// `[settings] enabled`.
pub fn settingsEnabled(config: *Config) *bool {
    return &config.settings.enabled;
}

test "an accessor reaches its own field" {
    var config = Config{};
    const before = config.launcher.enabled;
    launcherEnabled(&config).* = !before;
    try std.testing.expectEqual(!before, config.launcher.enabled);
}
