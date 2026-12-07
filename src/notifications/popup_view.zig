// SPDX-License-Identifier: GPL-3.0-or-later
//! What the popup cards show, copied out of the store: plain values (text,
//! the buttons, the scaled icon), so the drawing side never points into the
//! store. `CardList` rebuilds the copies when the store changed and keeps
//! the icons of cards whose content did not.

const std = @import("std");
const notification_module = @import("notification.zig");
const store_module = @import("notification_store.zig");
const markup = @import("markup.zig");
const popup_icon = @import("popup_icon.zig");

const Notification = notification_module.Notification;

/// Most action buttons a card shows (the `default` action is the card body).
pub const max_shown_actions = 3;
/// The action a click on the card body invokes, when the sender offers it.
pub const default_action_key = "default";

/// One button under the card's text.
pub const Button = notification_module.Action;

/// One popup card.
pub const Card = struct {
    id: u32,
    /// Changes when the content was replaced; see `Entry.revision`.
    revision: u32,
    app_name: notification_module.AppNameText = .{},
    summary: notification_module.SummaryText = .{},
    /// The body without markup.
    body: notification_module.BodyText = .{},
    received_unix_s: i64 = 0,
    buttons: [max_shown_actions]Button = undefined,
    button_count: usize = 0,
    /// The sender offers `default`, so a click on the body invokes it.
    has_default: bool = false,
    has_icon: bool = false,
    /// `popup_icon.icon_side` squared straight RGBA; valid when `has_icon`.
    icon: [popup_icon.icon_byte_count]u8 = undefined,

    /// The buttons shown, in the sender's order.
    pub fn buttonSlice(self: *const Card) []const Button {
        return self.buttons[0..self.button_count];
    }

    /// What a click on the card body asks for.
    pub fn bodyClick(self: *const Card) Click {
        if (!self.has_default) return .{ .dismiss = self.id };
        return .{ .invoke = .{ .id = self.id, .key = notification_module.ActionKeyText.of(default_action_key) } };
    }

    /// What a click on button `index` asks for.
    pub fn buttonClick(self: *const Card, index: usize) Click {
        return .{ .invoke = .{ .id = self.id, .key = self.buttons[index].key } };
    }
};

/// What a click on a card asks the server for.
pub const Click = union(enum) {
    /// Close the notification as dismissed (the close spot, or the body
    /// without a default action).
    dismiss: u32,
    /// Tell the sender the user chose an action, then close it.
    invoke: Invoke,

    pub const Invoke = struct {
        id: u32,
        key: notification_module.ActionKeyText,
    };
};

/// Copies the parts of `notification` a card shows; the icon is left to
/// the caller.
pub fn cardFrom(notification: *const Notification, revision: u32) Card {
    var card = Card{
        .id = notification.id,
        .revision = revision,
        .app_name = notification.app_name,
        .summary = notification.summary,
        .received_unix_s = notification.received_unix_s,
    };
    var body_buffer: [notification_module.max_body_length]u8 = undefined;
    card.body = notification_module.BodyText.of(markup.strip(notification.body.slice(), &body_buffer));
    for (notification.actionSlice()) |action| {
        if (std.mem.eql(u8, action.key.slice(), default_action_key)) {
            card.has_default = true;
            continue;
        }
        if (card.button_count == max_shown_actions) continue;
        card.buttons[card.button_count] = action;
        card.button_count += 1;
    }
    return card;
}

/// The cards of the popups now showing, newest first. Owns its list; free
/// with `deinit`.
pub const CardList = struct {
    allocator: std.mem.Allocator,
    cards: std.ArrayList(Card) = .empty,
    /// The store generation the cards were built from; null before the first.
    built_generation: ?u32 = null,

    /// An empty list.
    pub fn init(allocator: std.mem.Allocator) CardList {
        return .{ .allocator = allocator };
    }

    /// Frees the list.
    pub fn deinit(self: *CardList) void {
        self.cards.deinit(self.allocator);
    }

    /// Forgets every card (the server stopped).
    pub fn clear(self: *CardList) void {
        self.cards.clearRetainingCapacity();
        self.built_generation = null;
    }

    /// True when `store` changed since the last `rebuild`.
    pub fn isStale(self: *const CardList, store: *const store_module.Store) bool {
        return self.built_generation != store.generation;
    }

    /// Makes the cards of `store`'s popups. An icon is loaded only for a
    /// card that is new or whose content was replaced; others keep theirs.
    /// `finder` is null when named icons are not looked up.
    pub fn rebuild(self: *CardList, store: *const store_module.Store, finder: ?*const popup_icon.IconFinder) !void {
        var fresh: std.ArrayList(Card) = .empty;
        errdefer fresh.deinit(self.allocator);
        for (store.entries.items) |*entry| {
            if (!entry.popup) continue;
            const card = try fresh.addOne(self.allocator);
            card.* = cardFrom(&entry.notification, entry.revision);
            if (self.find(card.id, card.revision)) |old| {
                card.has_icon = old.has_icon;
                card.icon = old.icon;
            } else {
                card.has_icon = popup_icon.load(self.allocator, finder, &entry.notification, &card.icon);
            }
        }
        self.cards.deinit(self.allocator);
        self.cards = fresh;
        self.built_generation = store.generation;
    }

    fn find(self: *const CardList, id: u32, revision: u32) ?*const Card {
        for (self.cards.items) |*card| {
            if (card.id == id and card.revision == revision) return card;
        }
        return null;
    }
};

const testing = std.testing;

fn testNotification() Notification {
    var notification = Notification{};
    notification.app_name = notification_module.AppNameText.of("mail");
    notification.summary = notification_module.SummaryText.of("Hi");
    notification.body = notification_module.BodyText.of("<b>bold</b> &amp; plain");
    return notification;
}

test "a card has plain text and no default button" {
    var notification = testNotification();
    notification.id = 7;
    notification.addAction("default", "Open");
    notification.addAction("reply", "Reply");
    const card = cardFrom(&notification, 1);
    try testing.expectEqualStrings("bold & plain", card.body.slice());
    try testing.expectEqual(@as(usize, 1), card.buttonSlice().len);
    try testing.expectEqualStrings("reply", card.buttonSlice()[0].key.slice());
    try testing.expectEqualStrings("default", card.bodyClick().invoke.key.slice());
    try testing.expectEqualStrings("reply", card.buttonClick(0).invoke.key.slice());
}

test "a card without a default action is dismissed by a body click" {
    var notification = testNotification();
    notification.id = 3;
    const card = cardFrom(&notification, 1);
    try testing.expectEqual(Click{ .dismiss = 3 }, card.bodyClick());
}

test "at most three buttons are shown" {
    var notification = testNotification();
    for (0..notification_module.max_action_count) |_| notification.addAction("k", "L");
    try testing.expectEqual(@as(usize, max_shown_actions), cardFrom(&notification, 1).button_count);
}

test "the list follows the store's popups, newest first" {
    var store = store_module.Store.init(testing.allocator, .{ .default_timeout_ms = 5000, .max_popups = 4, .history_size = 10, .dnd = false });
    defer store.deinit();
    var list = CardList.init(testing.allocator);
    defer list.deinit();
    try testing.expect(list.isStale(&store));

    var first = testNotification();
    first.summary = notification_module.SummaryText.of("first");
    _ = try store.add(.{ .notification = first }, 0);
    const second_id = try store.add(.{ .notification = testNotification() }, 0);
    try list.rebuild(&store, null);
    try testing.expect(!list.isStale(&store));
    try testing.expectEqual(@as(usize, 2), list.cards.items.len);
    try testing.expectEqual(second_id, list.cards.items[0].id);

    store.setDnd(true);
    try list.rebuild(&store, null);
    try testing.expectEqual(@as(usize, 0), list.cards.items.len);
}
