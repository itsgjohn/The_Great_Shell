// SPDX-License-Identifier: GPL-3.0-or-later
//! Reads the `a{sv}` hints of a `Notify` call: urgency, transient, an icon
//! path and icon pixels. Other hints are skipped.

const std = @import("std");
const Message = @import("../dbus/message.zig").Message;
const notification = @import("notification.zig");
const image_hint = @import("image_hint.zig");

/// The hints the shell uses. Owns `image`.
pub const Hints = struct {
    urgency: notification.Urgency = .normal,
    transient: bool = false,
    image: ?notification.Image = null,
    /// Ranks the image hints so the newest spelling wins; see `imageRank`.
    image_rank: u8 = 0,
    image_path: notification.IconText = .{},

    /// Frees the image.
    pub fn deinit(self: *Hints, allocator: std.mem.Allocator) void {
        if (self.image) |image| allocator.free(image.pixels);
        self.image = null;
    }
};

const image_signature = "iiibiiay";

/// Reads the dictionary the reader is positioned on. On error the caller
/// still calls `deinit` on what was filled in.
pub fn read(allocator: std.mem.Allocator, message: Message, hints: *Hints) !void {
    if (!try message.enterContainer(.array, "{sv}")) return error.InvalidArgs;
    while (try message.enterContainer(.dict_entry, "sv")) {
        const key = try message.readString();
        try readValue(allocator, message, key, hints);
        try message.exitContainer();
    }
    try message.exitContainer();
}

// Reads the variant after `key`; values of a type the key should not have
// are skipped rather than refused, as senders are not always careful.
fn readValue(allocator: std.mem.Allocator, message: Message, key: []const u8, hints: *Hints) !void {
    if (!try message.enterContainer(.variant, null)) return;
    const next = (try message.peekType()) orelse return message.exitContainer();
    const contents = next.contents orelse "";
    if (std.mem.eql(u8, key, "urgency") and next.type_char == 'y') {
        hints.urgency = notification.Urgency.fromByte(try message.readByte());
    } else if (std.mem.eql(u8, key, "transient") and next.type_char == 'b') {
        hints.transient = try message.readBool();
    } else if (std.mem.eql(u8, key, "image-path") and next.type_char == 's') {
        hints.image_path = notification.IconText.of(try message.readString());
    } else if (imageRank(key) > hints.image_rank and std.mem.eql(u8, contents, image_signature)) {
        try readImage(allocator, message, hints, imageRank(key));
    }
    try message.exitContainer();
}

/// How much an image hint is preferred; 0 means the key is no image hint.
/// `image-data` is the current name, the others are older spellings.
fn imageRank(key: []const u8) u8 {
    if (std.mem.eql(u8, key, "image-data")) return 3;
    if (std.mem.eql(u8, key, "image_data")) return 2;
    if (std.mem.eql(u8, key, "icon_data")) return 1;
    return 0;
}

fn readImage(allocator: std.mem.Allocator, message: Message, hints: *Hints, rank: u8) !void {
    if (!try message.enterContainer(.structure, image_signature)) return;
    const raw = image_hint.RawImage{
        .width = try message.readInt32(),
        .height = try message.readInt32(),
        .row_stride = try message.readInt32(),
        .has_alpha = try message.readBool(),
        .bits_per_sample = try message.readInt32(),
        .channels = try message.readInt32(),
        .data = try message.readBytes(),
    };
    try message.exitContainer();
    // A picture the shell cannot use only costs the picture, not the notification.
    const image = image_hint.convert(allocator, raw) catch |err| switch (err) {
        error.UnsupportedImage => return,
        else => return err,
    };
    hints.deinit(allocator);
    hints.image = image;
    hints.image_rank = rank;
}

test "image hint ranks prefer the newest spelling" {
    try std.testing.expect(imageRank("image-data") > imageRank("image_data"));
    try std.testing.expect(imageRank("image_data") > imageRank("icon_data"));
    try std.testing.expectEqual(@as(u8, 0), imageRank("urgency"));
}
