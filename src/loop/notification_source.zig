// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the notification server into the loop: one slot for its session
//! bus, open only while `[notifications] enabled` is true, and the expiry
//! timer folded into the poll timeout. It copies the popups out of the
//! store into cards for the popup surface and carries card clicks back.

const std = @import("std");
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const Popups = @import("../notifications/popup_stack.zig").Popups;
const Server = @import("../notifications/server.zig").Server;
const popup_view = @import("../notifications/popup_view.zig");
const IconFinder = @import("../notifications/popup_icon.zig").IconFinder;
const tray_service = @import("../tray/tray_service.zig");
const poll_slot = @import("poll_slot.zig");
const panel_data = @import("../controls/panel_data.zig");
const notification_module = @import("../notifications/notification.zig");
const spawner = @import("../launcher/spawner.zig");

/// The key of the "Open folder" action on the shell's own notifications.
pub const open_folder_action = "open-folder";
/// Longest folder an "Open folder" action can open.
const max_folder_length = 1024;
/// The program that opens a folder in the user's file manager.
const folder_opener = "xdg-open";

const log = std.log.scoped(.notifications);

/// The notification server as a loop source (see `sources.zig`). It owns its
/// own bus connection: the tray's bus is open only while the tray is shown,
/// so sharing it would tie the two features together.
pub const NotificationSource = struct {
    /// Poll slots this source needs: the bus.
    pub const slot_count = 1;

    io: std.Io,
    allocator: std.mem.Allocator,
    /// Where icon themes are looked for (shared with the tray).
    environment: tray_service.Environment,
    server: ?*Server = null,
    /// Set by `setPollFds` when the server has work due without a readable fd.
    work_due: bool = false,
    /// The popups as cards, rebuilt when the store changes.
    cards: popup_view.CardList,
    /// Looks up named icons; null while closed or when the paths failed.
    finder: ?IconFinder = null,
    corner: schema.NotificationCorner = .top_right,
    /// The shell's own notification whose "Open folder" opens `folder`
    /// (0: none). Only the newest one keeps its folder.
    folder_notification_id: u32 = 0,
    folder: [max_folder_length]u8 = undefined,
    folder_length: usize = 0,

    /// A closed source; `sync` opens it when the config enables notifications.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: tray_service.Environment) NotificationSource {
        return .{ .io = io, .allocator = allocator, .environment = environment, .cards = popup_view.CardList.init(allocator) };
    }

    /// Opens or closes the server to match `config`. A server that is kept
    /// takes the new numbers. A failed start was logged by `Server.open`; the
    /// next reload tries again.
    pub fn sync(self: *NotificationSource, config: *const schema.Config) void {
        const wanted = config.notifications.enabled;
        self.corner = config.notifications.corner;
        if (self.server) |server| {
            if (!wanted) return self.close();
            server.applyConfig(config.notifications);
            self.openFinder(config.tray.icon_theme.slice());
            return;
        }
        if (!wanted) return;
        self.server = Server.open(self.allocator, config.notifications) catch null;
        if (self.server != null) self.openFinder(config.tray.icon_theme.slice());
    }

    // (Re)opens the icon lookup for `theme`; without it cards show only
    // `image-data` pictures.
    fn openFinder(self: *NotificationSource, theme: []const u8) void {
        self.closeFinder();
        const environment = self.environment;
        self.finder = IconFinder.init(self.allocator, self.io, theme, environment.data_dirs, environment.home) catch |err| {
            log.warn("notifications: no icon lookup: {s}", .{@errorName(err)});
            return;
        };
    }

    fn closeFinder(self: *NotificationSource) void {
        if (self.finder) |*finder| finder.deinit();
        self.finder = null;
    }

    /// Stops the server, if open, and forgets its cards.
    pub fn close(self: *NotificationSource) void {
        if (self.server) |server| server.stop();
        self.server = null;
        self.closeFinder();
        self.cards.deinit();
        self.cards = popup_view.CardList.init(self.allocator);
    }

    /// Points the slot at the bus and returns how long `poll` may wait:
    /// until the bus or the next expiry needs us, forever when neither does.
    pub fn setPollFds(self: *NotificationSource, slots: *[slot_count]posix.pollfd) i32 {
        slots[0].fd = poll_slot.unused_fd;
        self.work_due = false;
        const server = self.server orelse return poll_slot.wait_forever;
        // A failing bus is seen and handled by the next `process`.
        slots[0] = server.pollFd() catch return self.dueNow();
        // A click or a command changed the store: the cards follow at once.
        if (self.cards.isStale(&server.store)) return self.dueNow();
        const timeout_ms = server.timeoutMs() catch return self.dueNow();
        self.work_due = timeout_ms >= 0;
        return timeout_ms;
    }

    fn dueNow(self: *NotificationSource) i32 {
        self.work_due = true;
        return 0;
    }

    /// Lets the server handle its bus and timers; true when the popups
    /// changed and should be shown again. A broken bus stops the server
    /// until the next reload.
    pub fn process(self: *NotificationSource, slots: *const [slot_count]posix.pollfd) bool {
        const server = self.server orelse return false;
        if (slots[0].revents != 0 or self.work_due) {
            _ = server.process() catch |err| {
                log.warn("notifications: stopped: {s}", .{@errorName(err)});
                self.close();
                return true;
            };
        }
        return self.refreshCards(server);
    }

    // Rebuilds the cards when the store changed; true when it did.
    fn refreshCards(self: *NotificationSource, server: *const Server) bool {
        if (!self.cards.isStale(&server.store)) return false;
        const finder = if (self.finder) |*open| open else null;
        self.cards.rebuild(&server.store, finder) catch |err| {
            log.warn("notifications: cannot build the popups: {s}", .{@errorName(err)});
            return false;
        };
        return true;
    }

    /// Hands the popups to the bars' popup surface.
    pub fn show(self: *const NotificationSource, bars: *BarSet) void {
        bars.showOverlay(.notifications, Popups{ .corner = self.corner, .cards = self.cards.cards.items });
    }

    /// Copies the newest history entries and Do Not Disturb into the control
    /// centre's `notifications`; without a server it is switched off.
    pub fn fillControlsData(self: *const NotificationSource, notifications: *panel_data.Notifications) void {
        notifications.* = .{};
        const server = self.server orelse return;
        const store = &server.store;
        notifications.enabled = true;
        notifications.dnd = store.settings.dnd;
        notifications.total = @intCast(@min(store.historyCount(), std.math.maxInt(u16)));
        for (store.entries.items) |entry| {
            if (!entry.in_history) continue;
            if (notifications.count == panel_data.history_rows) return;
            const held = &entry.notification;
            notifications.rows[notifications.count] = .{
                .id = held.id,
                .app = held.app_name,
                .summary = .of(held.summary.slice()),
                .received_unix_s = held.received_unix_s,
            };
            notifications.count += 1;
        }
    }

    /// Turns Do Not Disturb on or off (the control centre's toggle).
    pub fn setDnd(self: *NotificationSource, on: bool) void {
        const server = self.server orelse return;
        server.setDnd(on);
    }

    /// Uses history entry `id`: its default action, else it is dropped.
    pub fn pickFromHistory(self: *NotificationSource, id: u32) void {
        const server = self.server orelse return;
        _ = server.pickFromHistory(id);
    }

    /// Empties the history (the control centre's "Clear all").
    pub fn clearHistory(self: *NotificationSource) void {
        const server = self.server orelse return;
        server.clear();
    }

    /// Posts a notification from the shell itself. With `folder`, its
    /// `open_folder_action` opens that folder. False while the server is off
    /// or when it could not be added (logged).
    pub fn postInternal(self: *NotificationSource, notification: notification_module.Notification, folder: ?[]const u8) bool {
        const server = self.server orelse return false;
        const id = server.postInternal(notification) catch |err| {
            log.warn("notifications: cannot post: {s}", .{@errorName(err)});
            return false;
        };
        const path = folder orelse return true;
        if (path.len > max_folder_length) return true;
        @memcpy(self.folder[0..path.len], path);
        self.folder_length = path.len;
        self.folder_notification_id = id;
        return true;
    }

    // Opens the remembered folder when its notification's action was chosen.
    fn openFolderFor(self: *NotificationSource, id: u32, key: []const u8) void {
        if (id == 0 or id != self.folder_notification_id) return;
        if (!std.mem.eql(u8, key, open_folder_action)) return;
        const folder = self.folder[0..self.folder_length];
        spawner.spawnDetached(self.allocator, &.{ folder_opener, folder }, null) catch |err| {
            log.warn("notifications: cannot open {s}: {s}", .{ folder, @errorName(err) });
        };
    }

    /// Carries out a click on a popup. The cards follow on the next
    /// `process`, which the stale store makes due at once.
    pub fn click(self: *NotificationSource, request: popup_view.Click) void {
        const server = self.server orelse return;
        switch (request) {
            .dismiss => |id| _ = server.dismiss(id),
            .invoke => |invoke| {
                if (server.invokeAction(invoke.id, invoke.key.slice())) self.openFolderFor(invoke.id, invoke.key.slice());
            },
        }
    }
};

test "the default config leaves the notification slot unused" {
    var source = NotificationSource.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();
    var slots: [NotificationSource.slot_count]posix.pollfd = @splat(poll_slot.empty);
    const config = schema.Config{};

    source.sync(&config);

    try std.testing.expect(source.server == null);
    try std.testing.expectEqual(poll_slot.wait_forever, source.setPollFds(&slots));
    try std.testing.expectEqual(poll_slot.unused_fd, slots[0].fd);
    try std.testing.expect(!source.process(&slots));
}
