// SPDX-License-Identifier: GPL-3.0-or-later
//! Decides which desktop app a window belongs to. A window only has an
//! `app_id`, and compositors fill it with different things (the desktop id,
//! the `StartupWMClass`, or just the program name), so three rules are tried
//! in order of how sure they are.

const std = @import("std");

/// What matching needs to know of an app.
pub const AppKey = struct {
    /// The desktop id without `.desktop`, such as `org.mozilla.firefox`.
    id: []const u8,
    /// The `StartupWMClass` of the desktop file; empty when it has none.
    wm_class: []const u8 = "",
};

const desktop_suffix = ".desktop";

/// `desktop_id` without a trailing `.desktop`.
pub fn stripDesktopSuffix(desktop_id: []const u8) []const u8 {
    if (std.mem.endsWith(u8, desktop_id, desktop_suffix)) return desktop_id[0 .. desktop_id.len - desktop_suffix.len];
    return desktop_id;
}

/// True when a window with `app_id` belongs to `app`: the id is equal, else
/// the `StartupWMClass` is equal, else the id's last dotted part is equal
/// ignoring case (`firefox` for `org.mozilla.firefox`).
pub fn matches(app_id: []const u8, app: AppKey) bool {
    if (app_id.len == 0) return false;
    if (std.mem.eql(u8, app_id, app.id)) return true;
    if (app.wm_class.len > 0 and std.ascii.eqlIgnoreCase(app_id, app.wm_class)) return true;
    return std.ascii.eqlIgnoreCase(app_id, lastPart(app.id));
}

fn lastPart(id: []const u8) []const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, id, '.') orelse return id;
    return id[dot + 1 ..];
}

test "an equal id matches" {
    try std.testing.expect(matches("foot", .{ .id = "foot" }));
    try std.testing.expect(matches("org.gnome.Calculator", .{ .id = "org.gnome.Calculator" }));
}

test "the StartupWMClass matches, ignoring case" {
    const app = AppKey{ .id = "google-chrome", .wm_class = "Google-chrome" };
    try std.testing.expect(matches("google-chrome", app));
    try std.testing.expect(matches("Google-chrome", app));
    try std.testing.expect(!matches("chromium", app));
}

test "the last dotted part of the id matches, ignoring case" {
    const app = AppKey{ .id = "org.mozilla.firefox" };
    try std.testing.expect(matches("firefox", app));
    try std.testing.expect(matches("Firefox", app));
    try std.testing.expect(!matches("mozilla", app));
}

test "an empty app id matches nothing" {
    try std.testing.expect(!matches("", .{ .id = "foot" }));
    try std.testing.expect(!matches("", .{ .id = "", .wm_class = "" }));
}

test "the desktop suffix is stripped once" {
    try std.testing.expectEqualStrings("foot", stripDesktopSuffix("foot.desktop"));
    try std.testing.expectEqualStrings("foot", stripDesktopSuffix("foot"));
}
