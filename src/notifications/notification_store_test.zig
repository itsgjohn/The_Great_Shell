// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests for `notification_store.zig`: the replace, repeat, expiry, history
//! and Do Not Disturb rules, with time passed in by hand.

const std = @import("std");
const notification_module = @import("notification.zig");
const store_module = @import("notification_store.zig");

const Notification = notification_module.Notification;
const Incoming = notification_module.Incoming;
const Store = store_module.Store;
const Settings = store_module.Settings;
const CloseReason = store_module.CloseReason;
const Closed = store_module.Closed;

const test_settings = Settings{ .default_timeout_ms = 5000, .max_popups = 3, .history_size = 4, .dnd = false };

fn makeIncoming(app: []const u8, summary: []const u8) Incoming {
    var notification = Notification{};
    notification.app_name = notification_module.AppNameText.of(app);
    notification.summary = notification_module.SummaryText.of(summary);
    return .{ .notification = notification };
}

fn expectClosed(store: *Store, id: u32, reason: CloseReason) !void {
    const pending = store.pendingClosed();
    try std.testing.expect(pending.len > 0);
    try std.testing.expectEqual(Closed{ .id = id, .reason = reason }, pending[pending.len - 1]);
}

test "a new notification gets an id, a popup and a history place" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const first = try store.add(makeIncoming("mail", "one"), 0);
    const second = try store.add(makeIncoming("mail", "two"), 0);
    try std.testing.expect(first != 0 and second != first);
    try std.testing.expectEqual(@as(usize, 2), store.popupCount());
    try std.testing.expectEqual(@as(usize, 2), store.historyCount());
    // Newest first.
    try std.testing.expectEqual(second, store.entries.items[0].notification.id);
}

test "popups are bounded and the evicted one is reported expired" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const oldest = try store.add(makeIncoming("a", "1"), 0);
    _ = try store.add(makeIncoming("a", "2"), 0);
    _ = try store.add(makeIncoming("a", "3"), 0);
    _ = try store.add(makeIncoming("a", "4"), 0);
    try std.testing.expectEqual(@as(usize, 3), store.popupCount());
    try expectClosed(&store, oldest, .expired);
    // Still in the history.
    try std.testing.expect(store.find(oldest) != null);
}

test "the history is bounded and drops the oldest" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const oldest = try store.add(makeIncoming("a", "1"), 0);
    for ([_][]const u8{ "2", "3", "4", "5" }) |summary| _ = try store.add(makeIncoming("a", summary), 0);
    try std.testing.expectEqual(@as(usize, 4), store.historyCount());
    // It was evicted from the popups first, so nothing keeps it now.
    try std.testing.expect(store.find(oldest) == null);
}

test "transient notifications show but are not kept" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    var incoming = makeIncoming("a", "t");
    incoming.notification.transient = true;
    const id = try store.add(incoming, 0);
    try std.testing.expectEqual(@as(usize, 1), store.popupCount());
    try std.testing.expectEqual(@as(usize, 0), store.historyCount());
    try std.testing.expect(try store.dismiss(id, .dismissed));
    try std.testing.expect(store.find(id) == null);
}

test "replaces_id updates in place and keeps the id" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const first = try store.add(makeIncoming("a", "old"), 0);
    _ = try store.add(makeIncoming("a", "other"), 0);
    var update = makeIncoming("a", "new");
    update.replaces_id = first;
    try std.testing.expectEqual(first, try store.add(update, 1000));
    try std.testing.expectEqual(@as(usize, 2), store.entries.items.len);
    // Still second in the list: replaced in place, not moved.
    try std.testing.expectEqual(first, store.entries.items[1].notification.id);
    try std.testing.expectEqualStrings("new", store.entries.items[1].notification.summary.slice());
    try std.testing.expectEqual(@as(?i64, 6000), store.entries.items[1].deadline_ms);
}

test "an unknown replaces_id makes a new notification" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    var incoming = makeIncoming("a", "x");
    incoming.replaces_id = 99;
    const id = try store.add(incoming, 0);
    try std.testing.expect(id != 99);
    try std.testing.expectEqual(@as(usize, 1), store.entries.items.len);
}

test "a repeat moves to the front with a fresh timer" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const first = try store.add(makeIncoming("a", "same"), 0);
    _ = try store.add(makeIncoming("a", "other"), 0);
    const again = try store.add(makeIncoming("a", "same"), 3000);
    try std.testing.expectEqual(first, again);
    try std.testing.expectEqual(@as(usize, 2), store.entries.items.len);
    try std.testing.expectEqual(first, store.entries.items[0].notification.id);
    try std.testing.expectEqual(@as(?i64, 8000), store.entries.items[0].deadline_ms);
}

test "a closed notification is not repeated, it gets a new id" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const first = try store.add(makeIncoming("a", "same"), 0);
    try std.testing.expect(try store.dismiss(first, .dismissed));
    const second = try store.add(makeIncoming("a", "same"), 0);
    try std.testing.expect(second != first);
}

test "notifications expire by the timer rule" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const normal = try store.add(makeIncoming("a", "n"), 0);
    var critical = makeIncoming("a", "c");
    critical.notification.urgency = .critical;
    const kept = try store.add(critical, 0);
    var forever = makeIncoming("a", "f");
    forever.expire_timeout_ms = 0;
    _ = try store.add(forever, 0);

    try std.testing.expectEqual(@as(?i64, 5000), store.nextDeadlineMs());
    try store.expireDue(4999);
    try std.testing.expectEqual(@as(usize, 0), store.pendingClosed().len);
    try store.expireDue(5000);
    try expectClosed(&store, normal, .expired);
    try std.testing.expectEqual(@as(usize, 1), store.pendingClosed().len);
    try std.testing.expectEqual(@as(?i64, null), store.nextDeadlineMs());
    try std.testing.expect(store.find(kept).?.popup);
    // An expired one stays in the history.
    try std.testing.expect(!store.find(normal).?.popup);
    try std.testing.expect(store.find(normal) != null);
}

test "do not disturb keeps the history but shows no popups" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    _ = try store.add(makeIncoming("a", "before"), 0);
    store.setDnd(true);
    try std.testing.expectEqual(@as(usize, 0), store.popupCount());
    _ = try store.add(makeIncoming("a", "during"), 0);
    try std.testing.expectEqual(@as(usize, 0), store.popupCount());
    try std.testing.expectEqual(@as(usize, 2), store.historyCount());
    store.setDnd(false);
    _ = try store.add(makeIncoming("a", "after"), 0);
    try std.testing.expectEqual(@as(usize, 1), store.popupCount());
}

test "dismiss reports the reason once and only for open notifications" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const id = try store.add(makeIncoming("a", "x"), 0);
    try std.testing.expect(try store.dismiss(id, .closed_by_call));
    try expectClosed(&store, id, .closed_by_call);
    try std.testing.expect(!try store.dismiss(id, .dismissed));
    try std.testing.expect(!try store.dismiss(12345, .dismissed));
    try std.testing.expectEqual(@as(usize, 1), store.pendingClosed().len);
    store.clearClosed();
    try std.testing.expectEqual(@as(usize, 0), store.pendingClosed().len);
}

test "clear closes the open ones as dismissed and empties the history" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const first = try store.add(makeIncoming("a", "1"), 0);
    _ = try store.add(makeIncoming("a", "2"), 0);
    try std.testing.expect(try store.dismiss(first, .dismissed));
    store.clearClosed();
    try store.clearAll();
    // Only the one still open is reported.
    try std.testing.expectEqual(@as(usize, 1), store.pendingClosed().len);
    try std.testing.expectEqual(CloseReason.dismissed, store.pendingClosed()[0].reason);
    try std.testing.expectEqual(@as(usize, 0), store.entries.items.len);
}

test "an update keeps its popup even when it is the oldest" {
    var store = Store.init(std.testing.allocator, .{ .default_timeout_ms = 5000, .max_popups = 1, .history_size = 10, .dnd = false });
    defer store.deinit();
    const first = try store.add(makeIncoming("a", "1"), 0);
    _ = try store.add(makeIncoming("a", "2"), 0);
    var update = makeIncoming("a", "1 again");
    update.replaces_id = first;
    _ = try store.add(update, 0);
    try std.testing.expect(store.find(first).?.popup);
    try std.testing.expectEqual(@as(usize, 1), store.popupCount());
}

test "images are freed with their entry" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    var incoming = makeIncoming("a", "pic");
    const pixels = try std.testing.allocator.alloc(u8, notification_module.imageByteCount(2, 2));
    incoming.notification.image = .{ .width = 2, .height = 2, .pixels = pixels };
    const id = try store.add(incoming, 0);
    // A repeat replaces the stored image with the new one; the old is freed.
    var repeat = makeIncoming("a", "pic");
    const more = try std.testing.allocator.alloc(u8, notification_module.imageByteCount(1, 1));
    repeat.notification.image = .{ .width = 1, .height = 1, .pixels = more };
    try std.testing.expectEqual(id, try store.add(repeat, 0));
    try std.testing.expect(try store.dismiss(id, .dismissed));
}

test "ids skip zero when the counter wraps" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    store.last_id = std.math.maxInt(u32);
    try std.testing.expectEqual(@as(u32, 1), try store.add(makeIncoming("a", "x"), 0));
}

test "a replacement gets a new revision under the same id" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const id = try store.add(makeIncoming("mail", "one"), 0);
    const first_revision = store.find(id).?.revision;
    var replacement = makeIncoming("mail", "changed");
    replacement.replaces_id = id;
    try std.testing.expectEqual(id, try store.add(replacement, 0));
    try std.testing.expect(store.find(id).?.revision != first_revision);
}

test "forgetting a notification closes it and takes it out of the history" {
    var store = Store.init(std.testing.allocator, test_settings);
    defer store.deinit();
    const first = try store.add(makeIncoming("a", "one"), 0);
    const second = try store.add(makeIncoming("b", "two"), 0);
    _ = try store.dismiss(first, .dismissed);
    store.clearClosed();

    try std.testing.expect(try store.forget(first));
    try std.testing.expectEqual(@as(usize, 1), store.historyCount());
    try std.testing.expect(store.find(first) == null);

    try std.testing.expect(try store.forget(second));
    try expectClosed(&store, second, .dismissed);
    try std.testing.expectEqual(@as(usize, 0), store.entries.items.len);
    try std.testing.expect(!(try store.forget(second)));
}
