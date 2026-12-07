// SPDX-License-Identifier: GPL-3.0-or-later
//! Tests for the watcher and host on a private bus. A fake tray item is
//! exported on its own connection, registers with the watcher the host
//! serves, and changes or leaves while the host's state is watched.

const std = @import("std");
const Bus = @import("../dbus/bus.zig").Bus;
const Message = @import("../dbus/message.zig").Message;
const Interface = @import("../dbus/interface.zig").Interface;
const ExportedObject = @import("../dbus/object.zig").ExportedObject;
const callbacks = @import("../dbus/callbacks.zig");
const test_bus_module = @import("../dbus/test_bus.zig");
const host_module = @import("host.zig");
const tray_state = @import("tray_state.zig");
const watcher_module = @import("watcher.zig");

const Host = host_module.Host;

const item_path = "/StatusNotifierItem";
const small_size = 16;
const large_size = 22;
const pixel_bytes = 4;
const large_fill_byte = 0x7f;

// What the fake item answers; tests change the fields.
const FakeItem = struct {
    icon_name: [:0]const u8 = "first-icon",

    fn fromContext(context: ?*anyopaque) *FakeItem {
        return @ptrCast(@alignCast(context.?));
    }

    fn getId(_: ?*anyopaque, value: Message) anyerror!void {
        try value.appendString("fake-id");
    }

    fn getTitle(_: ?*anyopaque, value: Message) anyerror!void {
        try value.appendString("Fake title");
    }

    fn getStatus(_: ?*anyopaque, value: Message) anyerror!void {
        try value.appendString("Active");
    }

    fn getIconName(context: ?*anyopaque, value: Message) anyerror!void {
        try value.appendString(fromContext(context).icon_name);
    }

    fn getPixmaps(_: ?*anyopaque, value: Message) anyerror!void {
        try value.openContainer(.array, "(iiay)");
        try appendPixmap(value, small_size, 1);
        try appendPixmap(value, large_size, large_fill_byte);
        try value.closeContainer();
    }

    fn appendPixmap(value: Message, size: u32, fill: u8) !void {
        var bytes: [large_size * large_size * pixel_bytes]u8 = undefined;
        const used = bytes[0 .. size * size * pixel_bytes];
        @memset(used, fill);
        try value.openContainer(.structure, "iiay");
        try value.appendInt32(@intCast(size));
        try value.appendInt32(@intCast(size));
        try value.appendBytes(used);
        try value.closeContainer();
    }
};

const item_interface: Interface = .{
    .name = "org.kde.StatusNotifierItem",
    .properties = &.{
        .{ .name = "Id", .signature = "s", .get = FakeItem.getId },
        .{ .name = "Title", .signature = "s", .get = FakeItem.getTitle },
        .{ .name = "Status", .signature = "s", .get = FakeItem.getStatus },
        .{ .name = "IconName", .signature = "s", .get = FakeItem.getIconName },
        .{ .name = "IconPixmap", .signature = "a(iiay)", .get = FakeItem.getPixmaps },
    },
    .signals = &.{.{ .name = "NewIcon" }},
};

const Predicate = *const fn (fixture: *Fixture) bool;

// A private bus, a host on one connection and a fake item on another.
const Fixture = struct {
    test_bus: test_bus_module.TestBus,
    host_bus: Bus,
    item_bus: ?Bus,
    host: *Host,
    item: FakeItem,
    item_object: ?*ExportedObject,
    waiting_for: Predicate,

    fn start(self: *Fixture) !void {
        try self.test_bus.start(std.testing.io);
        errdefer self.test_bus.stop(std.testing.io);
        self.host_bus = try Bus.openAddress(self.test_bus.address());
        errdefer self.host_bus.close();
        self.host = try Host.start(std.testing.allocator, self.host_bus);
        errdefer self.host.stop();
        self.item = .{};
        self.item_bus = try Bus.openAddress(self.test_bus.address());
        errdefer self.item_bus.?.close();
        self.item_object = try ExportedObject.create(std.testing.allocator, self.item_bus.?, item_path, &item_interface, &self.item);
    }

    fn stop(self: *Fixture) void {
        self.closeItem();
        self.host.stop();
        self.host_bus.close();
        self.test_bus.stop(std.testing.io);
    }

    // The item's connection goes away, as when its program exits.
    fn closeItem(self: *Fixture) void {
        if (self.item_object) |object| object.destroy();
        if (self.item_bus) |bus| bus.close();
        self.item_object = null;
        self.item_bus = null;
    }

    fn registerItem(self: *Fixture) !void {
        const call = try self.item_bus.?.newMethodCall(
            watcher_module.watcher_name,
            watcher_module.watcher_path,
            watcher_module.watcher_interface,
            "RegisterStatusNotifierItem",
        );
        defer call.unref();
        try call.appendString(item_path);
        try callbacks.callAsync(std.testing.allocator, self.item_bus.?, call, ignoreReply, null);
    }

    fn wait(self: *Fixture, predicate: Predicate) !void {
        self.waiting_for = predicate;
        var buses: [2]Bus = undefined;
        buses[0] = self.host_bus;
        var count: usize = 1;
        if (self.item_bus) |bus| {
            buses[1] = bus;
            count = 2;
        }
        try test_bus_module.pumpUntilCheck(buses[0..count], self, checkPredicate);
    }
};

fn ignoreReply(_: ?*anyopaque, _: Message) void {}

fn checkPredicate(context: ?*anyopaque) bool {
    const fixture: *Fixture = @ptrCast(@alignCast(context.?));
    return fixture.waiting_for(fixture);
}

fn hostShowsOneItem(fixture: *Fixture) bool {
    return fixture.host.state.visibleCount() == 1;
}

fn hostShowsNothing(fixture: *Fixture) bool {
    return fixture.host.state.items.items.len == 0;
}

fn hostSeesSecondIcon(fixture: *Fixture) bool {
    if (fixture.host.state.items.items.len == 0) return false;
    return std.mem.eql(u8, fixture.host.state.items.items[0].properties.icon_name, "second-icon");
}

test "an item that registers appears with its properties" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();

    try fixture.registerItem();
    try fixture.wait(hostShowsOneItem);
    const item = fixture.host.state.items.items[0];
    try std.testing.expectEqualStrings(try fixture.item_bus.?.uniqueName(), item.service);
    try std.testing.expectEqualStrings(item_path, item.path);
    try std.testing.expectEqualStrings("fake-id", item.properties.id);
    try std.testing.expectEqualStrings("Fake title", item.properties.title);
    try std.testing.expectEqualStrings("first-icon", item.currentIconName());
    try std.testing.expectEqual(tray_state.Status.active, item.properties.status);
    // Two sizes were offered; the 22 pixel one suits an 18 pixel icon.
    const pixmap = item.currentPixmap().?;
    try std.testing.expectEqual(@as(u32, large_size), pixmap.width);
    try std.testing.expect(pixmap.isConsistent());
    try std.testing.expectEqual(@as(u8, large_fill_byte), pixmap.argb_bytes[0]);
}

test "NewIcon makes the host read the changed icon name" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    try fixture.registerItem();
    try fixture.wait(hostShowsOneItem);
    const generation_before = fixture.host.state.generation;

    fixture.item.icon_name = "second-icon";
    const signal = try fixture.item_object.?.newSignal("NewIcon");
    defer signal.unref();
    try fixture.item_bus.?.send(signal);
    try fixture.wait(hostSeesSecondIcon);
    try std.testing.expect(fixture.host.state.generation != generation_before);
}

test "an item whose connection closes is removed" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    try fixture.registerItem();
    try fixture.wait(hostShowsOneItem);

    fixture.closeItem();
    try fixture.wait(hostShowsNothing);
    try std.testing.expectEqual(@as(usize, 0), fixture.host.watcher.?.item_names.items.len);
}

fn secondHostSeesOneItem(_: *Fixture) bool {
    return second_host.?.state.visibleCount() == 1;
}

// The second host of the "watcher already present" test.
var second_host: ?*Host = null;

test "with a watcher already present, a second host only follows it" {
    var fixture: Fixture = undefined;
    try fixture.start();
    defer fixture.stop();
    try fixture.registerItem();
    try fixture.wait(hostShowsOneItem);

    const second_bus = try Bus.openAddress(fixture.test_bus.address());
    defer second_bus.close();
    second_host = try Host.start(std.testing.allocator, second_bus);
    defer second_host = null;
    defer second_host.?.stop();
    try std.testing.expect(fixture.host.watcher != null);
    try std.testing.expect(second_host.?.watcher == null);

    fixture.waiting_for = secondHostSeesOneItem;
    try test_bus_module.pumpUntilCheck(&.{ fixture.host_bus, second_bus, fixture.item_bus.? }, &fixture, checkPredicate);
    try std.testing.expectEqualStrings("fake-id", second_host.?.state.items.items[0].properties.id);
}
