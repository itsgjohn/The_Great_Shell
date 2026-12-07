// SPDX-License-Identifier: GPL-3.0-or-later
//! One notification as the shell keeps it: the text fields in fixed buffers
//! with named size caps, the actions, and an optional icon image.

const std = @import("std");
const BoundedText = @import("bounded_text.zig").BoundedText;

pub const max_summary_length = 128;
pub const max_body_length = 512;
pub const max_app_name_length = 64;
/// Room for an icon name or a file path.
pub const max_icon_length = 160;
pub const max_action_key_length = 32;
pub const max_action_label_length = 48;
/// Actions beyond this many are dropped; the card shows three plus `default`.
pub const max_action_count = 6;
/// Longest side of a kept `image-data` icon, in pixels.
pub const max_image_side = 256;
const bytes_per_pixel = 4;

pub const SummaryText = BoundedText(max_summary_length);
pub const BodyText = BoundedText(max_body_length);
pub const AppNameText = BoundedText(max_app_name_length);
pub const IconText = BoundedText(max_icon_length);
pub const ActionKeyText = BoundedText(max_action_key_length);
pub const ActionLabelText = BoundedText(max_action_label_length);

/// How urgent the sender says the notification is (the `urgency` hint).
pub const Urgency = enum(u8) {
    low = 0,
    normal = 1,
    critical = 2,

    /// Maps the hint's byte; unknown values count as normal.
    pub fn fromByte(byte: u8) Urgency {
        return switch (byte) {
            0 => .low,
            2 => .critical,
            else => .normal,
        };
    }
};

/// A button the sender offered: `key` goes back in `ActionInvoked`.
pub const Action = struct {
    key: ActionKeyText = .{},
    label: ActionLabelText = .{},
};

/// An icon given as pixels, always 8-bit RGBA (not premultiplied).
pub const Image = struct {
    width: u32,
    height: u32,
    pixels: []u8,
};

/// The notification itself. Owns `image`; free with `deinit`.
pub const Notification = struct {
    /// Set by the store when the notification is added.
    id: u32 = 0,
    app_name: AppNameText = .{},
    /// An icon name or an absolute file path; may be empty.
    icon: IconText = .{},
    summary: SummaryText = .{},
    body: BodyText = .{},
    urgency: Urgency = .normal,
    /// Transient notifications are shown but not kept in the history.
    transient: bool = false,
    actions: [max_action_count]Action = undefined,
    action_count: usize = 0,
    image: ?Image = null,
    /// Wall-clock arrival time, for the `HH:MM` the card shows.
    received_unix_s: i64 = 0,

    /// Frees the image.
    pub fn deinit(self: *Notification, allocator: std.mem.Allocator) void {
        if (self.image) |image| allocator.free(image.pixels);
        self.image = null;
    }

    /// Adds an action; ignored when the list is full.
    pub fn addAction(self: *Notification, key: []const u8, label: []const u8) void {
        if (self.action_count == max_action_count) return;
        self.actions[self.action_count] = .{ .key = ActionKeyText.of(key), .label = ActionLabelText.of(label) };
        self.action_count += 1;
    }

    /// The actions in the order the sender gave them.
    pub fn actionSlice(self: *const Notification) []const Action {
        return self.actions[0..self.action_count];
    }

    /// True when `key` is one of the actions.
    pub fn hasAction(self: *const Notification, key: []const u8) bool {
        for (self.actionSlice()) |action| {
            if (std.mem.eql(u8, action.key.slice(), key)) return true;
        }
        return false;
    }

    /// True when app, summary and body match: the rule for a repeat.
    pub fn sameContent(self: *const Notification, other: *const Notification) bool {
        return self.app_name.eql(&other.app_name) and
            self.summary.eql(&other.summary) and
            self.body.eql(&other.body);
    }
};

/// What the server hands the store: the notification and how the sender
/// asked it to be treated.
pub const Incoming = struct {
    notification: Notification,
    /// Nonzero replaces that notification.
    replaces_id: u32 = 0,
    /// The sender's timeout in milliseconds: -1 default, 0 never.
    expire_timeout_ms: i32 = -1,
};

/// Bytes an image of `width` x `height` takes as RGBA.
pub fn imageByteCount(width: usize, height: usize) usize {
    return width * height * bytes_per_pixel;
}

test "urgency bytes map to levels" {
    try std.testing.expectEqual(Urgency.low, Urgency.fromByte(0));
    try std.testing.expectEqual(Urgency.normal, Urgency.fromByte(1));
    try std.testing.expectEqual(Urgency.critical, Urgency.fromByte(2));
    try std.testing.expectEqual(Urgency.normal, Urgency.fromByte(9));
}

test "actions are kept in order and capped" {
    var notification = Notification{};
    for (0..max_action_count + 2) |_| notification.addAction("key", "Label");
    try std.testing.expectEqual(@as(usize, max_action_count), notification.actionSlice().len);
    try std.testing.expect(notification.hasAction("key"));
    try std.testing.expect(!notification.hasAction("other"));
}

test "two notifications with the same app, summary and body repeat each other" {
    var first = Notification{};
    first.app_name = AppNameText.of("mail");
    first.summary = SummaryText.of("Hi");
    var second = first;
    try std.testing.expect(first.sameContent(&second));
    second.body = BodyText.of("more");
    try std.testing.expect(!first.sameContent(&second));
}

test "deinit frees the image" {
    var notification = Notification{};
    const pixels = try std.testing.allocator.alloc(u8, imageByteCount(1, 1));
    notification.image = .{ .width = 1, .height = 1, .pixels = pixels };
    notification.deinit(std.testing.allocator);
    try std.testing.expect(notification.image == null);
}
