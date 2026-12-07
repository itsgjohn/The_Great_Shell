// SPDX-License-Identifier: GPL-3.0-or-later
//! What the tray shows: the list of StatusNotifierItems and their properties,
//! as plain Zig data with no D-Bus types. `generation` goes up whenever
//! something visible changes, so the bar knows when to repaint.

const std = @import("std");

/// The icon size (pixels) the bar draws, used to pick one pixmap out of the
/// several sizes an item offers.
pub const wanted_icon_size: u32 = 18;
/// Bytes per pixel of an item pixmap (ARGB32).
pub const pixmap_bytes_per_pixel = 4;

/// An item's state as it asks to be shown.
pub const Status = enum {
    passive,
    active,
    needs_attention,

    /// Reads the `Status` property text. Unknown text counts as active, so a
    /// misbehaving item is still shown rather than hidden.
    pub fn parse(text: []const u8) Status {
        if (std.mem.eql(u8, text, "Passive")) return .passive;
        if (std.mem.eql(u8, text, "NeedsAttention")) return .needs_attention;
        return .active;
    }
};

/// One icon image: ARGB32 pixels, most significant byte (alpha) first, as
/// the StatusNotifierItem spec sends them. The bytes are owned.
pub const Pixmap = struct {
    width: u32,
    height: u32,
    argb_bytes: []u8,

    /// Whether the byte count matches the size.
    pub fn isConsistent(self: Pixmap) bool {
        const expected = @as(usize, self.width) * self.height * pixmap_bytes_per_pixel;
        return self.width > 0 and self.height > 0 and self.argb_bytes.len == expected;
    }
};

/// The properties of one item that the tray reads. All text and the pixmaps
/// are owned by whoever holds this value; `deinit` frees them.
pub const ItemProperties = struct {
    id: []u8 = &.{},
    title: []u8 = &.{},
    status: Status = .active,
    icon_name: []u8 = &.{},
    icon_theme_path: []u8 = &.{},
    icon_pixmap: ?Pixmap = null,
    attention_icon_name: []u8 = &.{},
    attention_pixmap: ?Pixmap = null,

    /// Frees all text and pixmaps with the allocator that made them.
    pub fn deinit(self: *ItemProperties, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        allocator.free(self.title);
        allocator.free(self.icon_name);
        allocator.free(self.icon_theme_path);
        allocator.free(self.attention_icon_name);
        if (self.icon_pixmap) |pixmap| allocator.free(pixmap.argb_bytes);
        if (self.attention_pixmap) |pixmap| allocator.free(pixmap.argb_bytes);
        self.* = .{};
    }

    /// True when both describe the same icon, title and status.
    pub fn eql(self: ItemProperties, other: ItemProperties) bool {
        return self.status == other.status and
            std.mem.eql(u8, self.id, other.id) and
            std.mem.eql(u8, self.title, other.title) and
            std.mem.eql(u8, self.icon_name, other.icon_name) and
            std.mem.eql(u8, self.icon_theme_path, other.icon_theme_path) and
            std.mem.eql(u8, self.attention_icon_name, other.attention_icon_name) and
            pixmapsEqual(self.icon_pixmap, other.icon_pixmap) and
            pixmapsEqual(self.attention_pixmap, other.attention_pixmap);
    }
};

fn pixmapsEqual(first: ?Pixmap, second: ?Pixmap) bool {
    if (first == null or second == null) return first == null and second == null;
    return first.?.width == second.?.width and
        first.?.height == second.?.height and
        std.mem.eql(u8, first.?.argb_bytes, second.?.argb_bytes);
}

/// One tray item: where it lives on the bus and what it last told us.
pub const Item = struct {
    /// The bus name it registered under (well-known or unique).
    service: []u8,
    path: []u8,
    /// The unique bus name that answered us; signals come from this name.
    owner: []u8,
    /// False until the first property read succeeds; unloaded items are
    /// not shown.
    loaded: bool,
    properties: ItemProperties,

    /// Whether the bar should draw it: loaded and not `Passive`.
    pub fn isVisible(self: Item) bool {
        return self.loaded and self.properties.status != .passive;
    }

    /// The icon name to draw now: the attention icon while the item asks for
    /// attention and has one, else the normal icon.
    pub fn currentIconName(self: Item) []const u8 {
        const properties = self.properties;
        if (properties.status == .needs_attention and properties.attention_icon_name.len > 0) {
            return properties.attention_icon_name;
        }
        return properties.icon_name;
    }

    /// The pixmap to draw now, chosen like `currentIconName`.
    pub fn currentPixmap(self: Item) ?Pixmap {
        const properties = self.properties;
        if (properties.status == .needs_attention and properties.attention_pixmap != null) {
            return properties.attention_pixmap;
        }
        return properties.icon_pixmap;
    }

    // True when a signal from `sender` on `path` belongs to this item.
    fn isSignalSource(self: Item, sender: []const u8, path: []const u8) bool {
        if (!std.mem.eql(u8, self.path, path)) return false;
        return std.mem.eql(u8, self.service, sender) or std.mem.eql(u8, self.owner, sender);
    }

    fn deinit(self: *Item, allocator: std.mem.Allocator) void {
        allocator.free(self.service);
        allocator.free(self.path);
        allocator.free(self.owner);
        self.properties.deinit(allocator);
    }
};

/// All tray items, in registration order.
pub const TrayState = struct {
    allocator: std.mem.Allocator,
    items: std.ArrayList(Item) = .empty,
    /// Goes up whenever the visible result may differ.
    generation: u32 = 0,

    /// Makes an empty state. Free with `deinit`.
    pub fn init(allocator: std.mem.Allocator) TrayState {
        return .{ .allocator = allocator };
    }

    /// Frees every item.
    pub fn deinit(self: *TrayState) void {
        for (self.items.items) |*item| item.deinit(self.allocator);
        self.items.deinit(self.allocator);
    }

    /// The item at `service` and `path`, if registered.
    pub fn find(self: *TrayState, service: []const u8, path: []const u8) ?*Item {
        for (self.items.items) |*item| {
            if (std.mem.eql(u8, item.service, service) and std.mem.eql(u8, item.path, path)) return item;
        }
        return null;
    }

    /// The item a signal came from, by sender (service or owner) and path.
    pub fn findBySignal(self: *TrayState, sender: []const u8, path: []const u8) ?*Item {
        for (self.items.items) |*item| {
            if (item.isSignalSource(sender, path)) return item;
        }
        return null;
    }

    /// Registers an item that has no properties yet. Returns false when it
    /// is already known. Not visible until `applyProperties`.
    pub fn add(self: *TrayState, service: []const u8, path: []const u8) !bool {
        if (self.find(service, path) != null) return false;
        const service_copy = try self.allocator.dupe(u8, service);
        errdefer self.allocator.free(service_copy);
        const path_copy = try self.allocator.dupe(u8, path);
        errdefer self.allocator.free(path_copy);
        const owner_copy = try self.allocator.dupe(u8, service);
        errdefer self.allocator.free(owner_copy);
        try self.items.append(self.allocator, .{
            .service = service_copy,
            .path = path_copy,
            .owner = owner_copy,
            .loaded = false,
            .properties = .{},
        });
        return true;
    }

    /// Stores freshly read properties for an item, taking ownership of them
    /// (they are freed here if nothing changed or the item is gone). `owner`
    /// is the unique name that answered. Returns false for an unknown item.
    pub fn applyProperties(
        self: *TrayState,
        service: []const u8,
        path: []const u8,
        owner: []const u8,
        properties: ItemProperties,
    ) !bool {
        var fresh = properties;
        const item = self.find(service, path) orelse {
            fresh.deinit(self.allocator);
            return false;
        };
        errdefer fresh.deinit(self.allocator);
        if (owner.len > 0 and !std.mem.eql(u8, owner, item.owner)) {
            const owner_copy = try self.allocator.dupe(u8, owner);
            self.allocator.free(item.owner);
            item.owner = owner_copy;
        }
        if (item.loaded and item.properties.eql(fresh)) {
            fresh.deinit(self.allocator);
            return true;
        }
        item.properties.deinit(self.allocator);
        item.properties = fresh;
        item.loaded = true;
        self.generation +%= 1;
        return true;
    }

    /// Removes one item. Returns whether it existed.
    pub fn remove(self: *TrayState, service: []const u8, path: []const u8) bool {
        for (self.items.items, 0..) |item, index| {
            if (!std.mem.eql(u8, item.service, service) or !std.mem.eql(u8, item.path, path)) continue;
            self.removeAt(index);
            return true;
        }
        return false;
    }

    /// Removes every item of `service` (it left the bus). Returns how many.
    pub fn removeService(self: *TrayState, service: []const u8) usize {
        var removed: usize = 0;
        var index: usize = 0;
        while (index < self.items.items.len) {
            const item = self.items.items[index];
            if (std.mem.eql(u8, item.service, service) or std.mem.eql(u8, item.owner, service)) {
                self.removeAt(index);
                removed += 1;
            } else {
                index += 1;
            }
        }
        return removed;
    }

    /// How many items the bar should draw.
    pub fn visibleCount(self: *const TrayState) usize {
        var count: usize = 0;
        for (self.items.items) |item| {
            if (item.isVisible()) count += 1;
        }
        return count;
    }

    fn removeAt(self: *TrayState, index: usize) void {
        var item = self.items.orderedRemove(index);
        // Only a shown item changes what the bar draws.
        if (item.isVisible()) self.generation +%= 1;
        item.deinit(self.allocator);
    }
};

/// Picks the pixmap closest to `wanted_icon_size`: the smallest one at least
/// that big, else the largest. Returns an index into `sizes`, or null when
/// the list is empty. Pure, so the tests need no bus.
pub fn pickSizeIndex(sizes: []const u32) ?usize {
    var best: ?usize = null;
    for (sizes, 0..) |size, index| {
        const current = best orelse {
            best = index;
            continue;
        };
        if (isBetterSize(size, sizes[current])) best = index;
    }
    return best;
}

fn isBetterSize(candidate: u32, current: u32) bool {
    const candidate_fits = candidate >= wanted_icon_size;
    const current_fits = current >= wanted_icon_size;
    if (candidate_fits and current_fits) return candidate < current;
    if (candidate_fits != current_fits) return candidate_fits;
    return candidate > current;
}

fn testProperties(title: []const u8, status: Status) !ItemProperties {
    const allocator = std.testing.allocator;
    const title_copy = try allocator.dupe(u8, title);
    return .{ .title = title_copy, .status = status };
}

test "added items are hidden until their properties arrive" {
    var state = TrayState.init(std.testing.allocator);
    defer state.deinit();
    try std.testing.expect(try state.add(":1.2", "/Item"));
    try std.testing.expect(!try state.add(":1.2", "/Item"));
    try std.testing.expectEqual(@as(usize, 0), state.visibleCount());

    try std.testing.expect(try state.applyProperties(":1.2", "/Item", ":1.2", try testProperties("one", .active)));
    try std.testing.expectEqual(@as(usize, 1), state.visibleCount());
    try std.testing.expectEqual(@as(u32, 1), state.generation);
}

test "identical properties do not bump the generation" {
    var state = TrayState.init(std.testing.allocator);
    defer state.deinit();
    _ = try state.add(":1.2", "/Item");
    _ = try state.applyProperties(":1.2", "/Item", ":1.2", try testProperties("one", .active));
    _ = try state.applyProperties(":1.2", "/Item", ":1.2", try testProperties("one", .active));
    try std.testing.expectEqual(@as(u32, 1), state.generation);
    _ = try state.applyProperties(":1.2", "/Item", ":1.2", try testProperties("two", .active));
    try std.testing.expectEqual(@as(u32, 2), state.generation);
}

test "passive items are not visible" {
    var state = TrayState.init(std.testing.allocator);
    defer state.deinit();
    _ = try state.add(":1.2", "/Item");
    _ = try state.applyProperties(":1.2", "/Item", ":1.2", try testProperties("one", .passive));
    try std.testing.expectEqual(@as(usize, 0), state.visibleCount());
}

test "properties for an unknown item are freed" {
    var state = TrayState.init(std.testing.allocator);
    defer state.deinit();
    try std.testing.expect(!try state.applyProperties(":1.2", "/Item", ":1.2", try testProperties("one", .active)));
}

test "removeService drops items by name or owner and bumps the generation" {
    var state = TrayState.init(std.testing.allocator);
    defer state.deinit();
    _ = try state.add("org.app", "/One");
    _ = try state.add("org.app", "/Two");
    _ = try state.add(":1.7", "/Other");
    _ = try state.applyProperties("org.app", "/One", ":1.3", try testProperties("one", .active));
    const before = state.generation;
    try std.testing.expectEqual(@as(usize, 1), state.removeService(":1.3"));
    try std.testing.expectEqual(@as(usize, 1), state.removeService("org.app"));
    try std.testing.expectEqual(@as(usize, 1), state.items.items.len);
    try std.testing.expect(state.generation != before);
    try std.testing.expect(!state.remove(":1.7", "/Missing"));
    try std.testing.expect(state.remove(":1.7", "/Other"));
}

test "the attention icon replaces the normal one while needed" {
    var properties = try testProperties("x", .needs_attention);
    properties.icon_name = try std.testing.allocator.dupe(u8, "normal");
    properties.attention_icon_name = try std.testing.allocator.dupe(u8, "alert");
    var item: Item = .{ .service = &.{}, .path = &.{}, .owner = &.{}, .loaded = true, .properties = properties };
    defer item.properties.deinit(std.testing.allocator);
    try std.testing.expectEqualStrings("alert", item.currentIconName());
    item.properties.status = .active;
    try std.testing.expectEqualStrings("normal", item.currentIconName());
}

test "pickSizeIndex prefers the smallest size that is big enough" {
    try std.testing.expectEqual(@as(?usize, 1), pickSizeIndex(&.{ 16, 22, 48 }));
    try std.testing.expectEqual(@as(?usize, 2), pickSizeIndex(&.{ 8, 12, 16 }));
    try std.testing.expectEqual(@as(?usize, 0), pickSizeIndex(&.{18}));
    try std.testing.expectEqual(@as(?usize, null), pickSizeIndex(&.{}));
}

test "status text maps to the enum" {
    try std.testing.expectEqual(Status.passive, Status.parse("Passive"));
    try std.testing.expectEqual(Status.needs_attention, Status.parse("NeedsAttention"));
    try std.testing.expectEqual(Status.active, Status.parse("whatever"));
}
