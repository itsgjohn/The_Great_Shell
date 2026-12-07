// SPDX-License-Identifier: GPL-3.0-or-later
//! Reads the reply of `Properties.GetAll` on `org.kde.StatusNotifierItem`
//! into `ItemProperties`. The only place that knows the property names and
//! their D-Bus types.

const std = @import("std");
const Message = @import("../dbus/message.zig").Message;
const tray_state = @import("tray_state.zig");

const ItemProperties = tray_state.ItemProperties;
const Pixmap = tray_state.Pixmap;

/// The interface items serve their properties on.
pub const item_interface = "org.kde.StatusNotifierItem";

/// Reads the `a{sv}` of a GetAll reply. Unknown properties are skipped and
/// missing ones stay empty. The caller owns the result (free it with
/// `ItemProperties.deinit`, or hand it to `TrayState.applyProperties`).
pub fn readProperties(allocator: std.mem.Allocator, reply: Message) !ItemProperties {
    var properties: ItemProperties = .{};
    errdefer properties.deinit(allocator);
    if (!try reply.enterContainer(.array, "{sv}")) return properties;
    while (try reply.enterContainer(.dict_entry, "sv")) {
        const name = try reply.readString();
        _ = try reply.enterContainer(.variant, null);
        try readOneProperty(allocator, reply, name, &properties);
        try reply.exitContainer();
        try reply.exitContainer();
    }
    try reply.exitContainer();
    return properties;
}

// Reads the value inside the variant already entered. A property of an
// unexpected type is ignored, because items in the wild are sloppy.
fn readOneProperty(allocator: std.mem.Allocator, reply: Message, name: []const u8, properties: *ItemProperties) !void {
    const next = (try reply.peekType()) orelse return;
    if (next.type_char == 's') {
        const text = try reply.readString();
        return storeText(allocator, name, text, properties);
    }
    if (next.type_char == 'a' and std.mem.eql(u8, next.contents orelse "", "(iiay)")) {
        const slot = pixmapSlot(name, properties) orelse return;
        return storePixmap(allocator, reply, slot);
    }
}

fn storeText(allocator: std.mem.Allocator, name: []const u8, text: [:0]const u8, properties: *ItemProperties) !void {
    if (std.mem.eql(u8, name, "Status")) {
        properties.status = tray_state.Status.parse(text);
        return;
    }
    const slot = textSlot(name, properties) orelse return;
    slot.* = try allocator.dupe(u8, text);
}

fn textSlot(name: []const u8, properties: *ItemProperties) ?*[]u8 {
    if (std.mem.eql(u8, name, "Id")) return &properties.id;
    if (std.mem.eql(u8, name, "Title")) return &properties.title;
    if (std.mem.eql(u8, name, "IconName")) return &properties.icon_name;
    if (std.mem.eql(u8, name, "IconThemePath")) return &properties.icon_theme_path;
    if (std.mem.eql(u8, name, "AttentionIconName")) return &properties.attention_icon_name;
    return null;
}

fn pixmapSlot(name: []const u8, properties: *ItemProperties) ?*?Pixmap {
    if (std.mem.eql(u8, name, "IconPixmap")) return &properties.icon_pixmap;
    if (std.mem.eql(u8, name, "AttentionIconPixmap")) return &properties.attention_pixmap;
    return null;
}

// Reads the `a(iiay)` and keeps only the size that suits the bar, so the
// state never holds a dozen sizes of one icon.
fn storePixmap(allocator: std.mem.Allocator, reply: Message, slot: *?Pixmap) !void {
    var best: ?Pixmap = null;
    errdefer if (best) |pixmap| allocator.free(pixmap.argb_bytes);
    _ = try reply.enterContainer(.array, "(iiay)");
    while (try reply.enterContainer(.structure, "iiay")) {
        const width = try reply.readInt32();
        const height = try reply.readInt32();
        const bytes = try reply.readBytes();
        try reply.exitContainer();
        best = try betterPixmap(allocator, best, width, height, bytes);
    }
    try reply.exitContainer();
    if (slot.*) |old| allocator.free(old.argb_bytes);
    slot.* = best;
}

// Returns `current` or a copy of the new candidate, whichever suits better.
fn betterPixmap(allocator: std.mem.Allocator, current: ?Pixmap, width: i32, height: i32, bytes: []const u8) !?Pixmap {
    if (width <= 0 or height <= 0) return current;
    const candidate: Pixmap = .{ .width = @intCast(width), .height = @intCast(height), .argb_bytes = @constCast(bytes) };
    if (!candidate.isConsistent()) return current;
    if (current) |existing| {
        const sizes = [_]u32{ existing.width, candidate.width };
        if (tray_state.pickSizeIndex(&sizes) == 0) return current;
    }
    // Copy first: if that fails, `current` is still intact for the caller.
    const copy = try allocator.dupe(u8, bytes);
    if (current) |existing| allocator.free(existing.argb_bytes);
    return .{ .width = candidate.width, .height = candidate.height, .argb_bytes = copy };
}
