// SPDX-License-Identifier: GPL-3.0-or-later
//! The notifications the shell holds: a history and the popups on screen,
//! with the rules for replacing, repeating, expiring and Do Not Disturb. It
//! knows nothing of D-Bus or drawing, so every rule is tested here. Time is
//! passed in (monotonic milliseconds) so tests need no clock.

const std = @import("std");
const notification_module = @import("notification.zig");
const expiry = @import("expiry.zig");

const Notification = notification_module.Notification;
const Incoming = notification_module.Incoming;

/// Why a notification closed, with the numbers the D-Bus signal uses.
pub const CloseReason = enum(u32) {
    expired = 1,
    dismissed = 2,
    closed_by_call = 3,
};

/// A `NotificationClosed` the server still has to send.
pub const Closed = struct {
    id: u32,
    reason: CloseReason,
};

/// The numbers the store follows; changed by config and IPC.
pub const Settings = struct {
    /// Timeout for notifications whose sender does not choose one.
    default_timeout_ms: u32,
    max_popups: u32,
    history_size: u32,
    /// Do Not Disturb: nothing is shown as a popup.
    dnd: bool,
};

/// One held notification and where it is in its life.
pub const Entry = struct {
    notification: Notification,
    /// The sender has not been told it closed yet.
    open: bool,
    /// Shown as a popup right now.
    popup: bool,
    /// Listed in the history (transient notifications never are).
    in_history: bool,
    /// When it expires (monotonic ms); null persists.
    deadline_ms: ?i64,
    /// Changes whenever the notification's content is replaced, so a
    /// drawing surface knows when to load its icon again.
    revision: u32,
};

/// Newest first. Owns every notification's image; free with `deinit`.
pub const Store = struct {
    allocator: std.mem.Allocator,
    settings: Settings,
    /// Newest first; an entry stays while it is open or in the history.
    entries: std.ArrayList(Entry) = .empty,
    /// Closes the server has not sent yet; see `takeClosed`.
    closed: std.ArrayList(Closed) = .empty,
    last_id: u32 = 0,
    /// The last `Entry.revision` handed out.
    last_revision: u32 = 0,
    /// Grows with every change a drawing surface would need to show.
    generation: u32 = 0,

    /// An empty store.
    pub fn init(allocator: std.mem.Allocator, settings: Settings) Store {
        return .{ .allocator = allocator, .settings = settings };
    }

    /// Frees everything, without sending any close.
    pub fn deinit(self: *Store) void {
        for (self.entries.items) |*entry| entry.notification.deinit(self.allocator);
        self.entries.deinit(self.allocator);
        self.closed.deinit(self.allocator);
    }

    /// Adds a notification and returns its id. A `replaces_id` that exists
    /// updates that entry in place; the same app, summary and body as an
    /// open one moves it to the front with a fresh timer, keeping its id.
    /// Takes over `incoming`'s image, also when it fails.
    pub fn add(self: *Store, incoming: Incoming, now_ms: i64) !u32 {
        var notification = incoming.notification;
        var image_is_ours = true;
        errdefer if (image_is_ours) notification.deinit(self.allocator);
        const deadline = self.deadlineAfter(now_ms, notification, incoming.expire_timeout_ms);

        const id = if (self.indexOfReplacement(incoming.replaces_id)) |index|
            self.refresh(index, notification, deadline, false)
        else if (self.indexOfRepeat(&notification)) |index|
            self.refresh(index, notification, deadline, true)
        else
            try self.insertNew(notification, deadline);
        // The entry holds the image now; a failure below must not free it.
        image_is_ours = false;
        try self.afterChange(id);
        return id;
    }

    /// Closes the open notification `id` for `reason`. False when there is
    /// no such open notification.
    pub fn dismiss(self: *Store, id: u32, reason: CloseReason) !bool {
        const index = self.indexOf(id) orelse return false;
        if (!self.entries.items[index].open) return false;
        try self.close(index, reason);
        return true;
    }

    /// Takes notification `id` out of the history, closing it first (reason
    /// dismissed) when the sender still has it open. False when it is not held.
    pub fn forget(self: *Store, id: u32) !bool {
        const index = self.indexOf(id) orelse return false;
        const entry = &self.entries.items[index];
        // Unlisted first, so closing an open one also drops it.
        entry.in_history = false;
        if (entry.open) try self.close(index, .dismissed) else self.removeIfUnused(index);
        self.generation +%= 1;
        return true;
    }

    /// Closes every open notification (reason dismissed) and forgets the
    /// whole history.
    pub fn clearAll(self: *Store) !void {
        while (self.entries.items.len > 0) {
            var entry = self.entries.orderedRemove(0);
            defer entry.notification.deinit(self.allocator);
            if (entry.open) try self.closed.append(self.allocator, .{ .id = entry.notification.id, .reason = .dismissed });
        }
        self.generation +%= 1;
    }

    /// Closes every notification whose time has come.
    pub fn expireDue(self: *Store, now_ms: i64) !void {
        var index: usize = 0;
        while (index < self.entries.items.len) {
            const entry = self.entries.items[index];
            const due = entry.open and entry.deadline_ms != null and entry.deadline_ms.? <= now_ms;
            if (!due) {
                index += 1;
                continue;
            }
            // Closing may remove the entry, so start the scan again.
            try self.close(index, .expired);
            index = 0;
        }
    }

    /// The earliest moment (monotonic ms) a notification expires, or null
    /// when none will.
    pub fn nextDeadlineMs(self: *const Store) ?i64 {
        var earliest: ?i64 = null;
        for (self.entries.items) |entry| {
            if (!entry.open) continue;
            const deadline = entry.deadline_ms orelse continue;
            if (earliest == null or deadline < earliest.?) earliest = deadline;
        }
        return earliest;
    }

    /// Turns Do Not Disturb on or off. Turning it on hides the popups at
    /// once (the notifications stay open and keep their timers).
    pub fn setDnd(self: *Store, on: bool) void {
        self.settings.dnd = on;
        if (!on) return;
        for (self.entries.items) |*entry| entry.popup = false;
        self.generation +%= 1;
    }

    /// Uses new numbers from the config and trims to them. Do Not Disturb is
    /// left alone: it is changed by `setDnd`.
    pub fn setLimits(self: *Store, default_timeout_ms: u32, max_popups: u32, history_size: u32) !void {
        self.settings.default_timeout_ms = default_timeout_ms;
        self.settings.max_popups = max_popups;
        self.settings.history_size = history_size;
        try self.trimPopups(0);
        self.trimHistory();
        self.generation +%= 1;
    }

    /// Hands over the closes to announce; the slice is valid until the next
    /// call that changes the store. Call `clearClosed` once they are sent.
    pub fn pendingClosed(self: *const Store) []const Closed {
        return self.closed.items;
    }

    /// Forgets the closes that were sent.
    pub fn clearClosed(self: *Store) void {
        self.closed.clearRetainingCapacity();
    }

    /// The entry with `id`, if held.
    pub fn find(self: *const Store, id: u32) ?*const Entry {
        const index = self.indexOf(id) orelse return null;
        return &self.entries.items[index];
    }

    /// How many popups are showing.
    pub fn popupCount(self: *const Store) usize {
        var count: usize = 0;
        for (self.entries.items) |entry| {
            if (entry.popup) count += 1;
        }
        return count;
    }

    /// How many notifications the history lists.
    pub fn historyCount(self: *const Store) usize {
        var count: usize = 0;
        for (self.entries.items) |entry| {
            if (entry.in_history) count += 1;
        }
        return count;
    }

    fn deadlineAfter(self: *const Store, now_ms: i64, notification: Notification, sender_timeout_ms: i32) ?i64 {
        const timeout = expiry.timeoutMs(notification.urgency, sender_timeout_ms, self.settings.default_timeout_ms) orelse return null;
        return now_ms + timeout;
    }

    fn indexOf(self: *const Store, id: u32) ?usize {
        for (self.entries.items, 0..) |entry, index| {
            if (entry.notification.id == id) return index;
        }
        return null;
    }

    // `replaces_id` 0 means "no replacement".
    fn indexOfReplacement(self: *const Store, id: u32) ?usize {
        if (id == 0) return null;
        return self.indexOf(id);
    }

    fn indexOfRepeat(self: *const Store, notification: *const Notification) ?usize {
        for (self.entries.items, 0..) |entry, index| {
            if (entry.open and entry.notification.sameContent(notification)) return index;
        }
        return null;
    }

    fn nextId(self: *Store) u32 {
        // 0 is "no id" in the protocol, so it is skipped when the counter wraps.
        self.last_id +%= 1;
        if (self.last_id == 0) self.last_id = 1;
        return self.last_id;
    }

    fn insertNew(self: *Store, notification: Notification, deadline: ?i64) !u32 {
        var kept = notification;
        kept.id = self.nextId();
        try self.entries.insert(self.allocator, 0, self.newEntry(kept, deadline));
        return kept.id;
    }

    // Puts `notification` into the entry at `index` under its old id.
    fn refresh(self: *Store, index: usize, notification: Notification, deadline: ?i64, to_front: bool) u32 {
        const entry = &self.entries.items[index];
        const id = entry.notification.id;
        var replacement = notification;
        replacement.id = id;
        entry.notification.deinit(self.allocator);
        entry.* = self.newEntry(replacement, deadline);
        if (to_front and index > 0) {
            const moved = self.entries.orderedRemove(index);
            // The list just lost one entry, so there is room.
            self.entries.insertAssumeCapacity(0, moved);
        }
        return id;
    }

    fn newEntry(self: *Store, notification: Notification, deadline: ?i64) Entry {
        self.last_revision +%= 1;
        return .{
            .notification = notification,
            .open = true,
            .popup = !self.settings.dnd,
            .in_history = !notification.transient,
            .deadline_ms = deadline,
            .revision = self.last_revision,
        };
    }

    fn afterChange(self: *Store, keep_id: u32) !void {
        try self.trimPopups(keep_id);
        self.trimHistory();
        self.generation +%= 1;
    }

    // Hides the oldest popups beyond the limit; they count as expired. The
    // popup of `keep_id` stays, so an update is never hidden at once.
    fn trimPopups(self: *Store, keep_id: u32) !void {
        while (self.popupCount() > self.settings.max_popups) {
            const index = self.oldestPopupExcept(keep_id) orelse return;
            try self.close(index, .expired);
        }
    }

    fn oldestPopupExcept(self: *const Store, keep_id: u32) ?usize {
        var index = self.entries.items.len;
        while (index > 0) {
            index -= 1;
            const entry = self.entries.items[index];
            if (entry.popup and entry.notification.id != keep_id) return index;
        }
        return null;
    }

    // Takes the oldest entries out of the history beyond its size; an entry
    // the sender still has open stays, just unlisted.
    fn trimHistory(self: *Store) void {
        while (self.historyCount() > self.settings.history_size) {
            var index = self.entries.items.len;
            while (index > 0) {
                index -= 1;
                if (!self.entries.items[index].in_history) continue;
                self.entries.items[index].in_history = false;
                self.removeIfUnused(index);
                break;
            }
        }
    }

    // Marks the entry closed, queues the signal and drops it unless the
    // history keeps it.
    fn close(self: *Store, index: usize, reason: CloseReason) !void {
        const entry = &self.entries.items[index];
        entry.open = false;
        entry.popup = false;
        entry.deadline_ms = null;
        try self.closed.append(self.allocator, .{ .id = entry.notification.id, .reason = reason });
        self.removeIfUnused(index);
        self.generation +%= 1;
    }

    fn removeIfUnused(self: *Store, index: usize) void {
        const entry = &self.entries.items[index];
        if (entry.open or entry.in_history) return;
        entry.notification.deinit(self.allocator);
        _ = self.entries.orderedRemove(index);
    }
};
