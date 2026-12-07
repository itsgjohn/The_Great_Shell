// SPDX-License-Identifier: GPL-3.0-or-later
//! The bar sections of the config: `[bar]` with the module lists of its
//! three areas, and the sections of single bar modules (`[clock]`, `[tray]`).

const std = @import("std");
const common = @import("common.zig");

const Name = common.Name;

/// Most modules one bar area (left, center or right) can hold.
pub const max_bar_modules = 8;

/// Smallest and largest bar height in pixels.
pub const min_bar_height = 16;
pub const max_bar_height = 128;

/// Things that can sit on the bar. The names are the ones used in the file.
pub const BarModule = enum { tags, title, clock, tray, audio, network, bluetooth, battery, music, controls };

/// Which screen edge the bar sticks to.
pub const BarPosition = enum { top, bottom };

/// An ordered list of bar modules with a fixed capacity.
pub const ModuleList = struct {
    items: [max_bar_modules]BarModule = undefined,
    len: usize = 0,

    /// Builds a list from `modules`; used for the defaults and in tests.
    pub fn of(comptime modules: []const BarModule) ModuleList {
        var list = ModuleList{};
        for (modules) |module| list.append(module) catch unreachable;
        return list;
    }

    /// Adds a module at the end; fails when the list is full.
    pub fn append(self: *ModuleList, module: BarModule) error{ListFull}!void {
        if (self.len == max_bar_modules) return error.ListFull;
        self.items[self.len] = module;
        self.len += 1;
    }

    /// The modules in order.
    pub fn slice(self: *const ModuleList) []const BarModule {
        return self.items[0..self.len];
    }
};

/// The top or bottom bar.
pub const Bar = struct {
    enabled: bool = true,
    position: BarPosition = .top,
    height: u32 = 36,
    left: ModuleList = ModuleList.of(&.{.tags}),
    center: ModuleList = ModuleList.of(&.{.title}),
    right: ModuleList = ModuleList.of(&.{.clock}),
    /// Icon drawn left of the bar label; empty means no icon.
    label_icon: Name = .{},
    /// Whether the modules that have a popout (a card with details under
    /// the module) open it on hover and click.
    popouts: bool = true,

    /// True when the bar is on and one of its areas holds `module`.
    pub fn shows(self: *const Bar, module: BarModule) bool {
        if (!self.enabled) return false;
        for ([_]*const ModuleList{ &self.left, &self.center, &self.right }) |area| {
            if (std.mem.indexOfScalar(BarModule, area.slice(), module) != null) return true;
        }
        return false;
    }

    /// True when the bar draws something that comes from Mango, so the
    /// shell needs to talk to Mango at all.
    pub fn needsMango(self: *const Bar) bool {
        return self.shows(.tags) or self.shows(.title);
    }
};

/// The clock module.
pub const Clock = struct { seconds: bool = false };

/// The tray module.
pub const Tray = struct {
    /// Icon theme searched for tray icons that only give a name.
    icon_theme: Name = Name.of("hicolor") catch unreachable,
};

test "the default tray icon theme is hicolor" {
    try std.testing.expectEqualStrings("hicolor", (Tray{}).icon_theme.slice());
}

test "a module list refuses more than its capacity" {
    var list = ModuleList{};
    for (0..max_bar_modules) |_| try list.append(.clock);
    try std.testing.expectError(error.ListFull, list.append(.clock));
    try std.testing.expectEqual(@as(usize, max_bar_modules), list.slice().len);
}

test "default bar areas hold one module each" {
    const bar = Bar{};
    try std.testing.expectEqualSlices(BarModule, &.{.tags}, bar.left.slice());
    try std.testing.expectEqualSlices(BarModule, &.{.title}, bar.center.slice());
    try std.testing.expectEqualSlices(BarModule, &.{.clock}, bar.right.slice());
}

test "the default bar needs Mango" {
    try std.testing.expect((Bar{}).needsMango());
}

test "a bar without tags or title, or a disabled bar, does not need Mango" {
    const clock_only = Bar{ .left = ModuleList.of(&.{.clock}), .center = ModuleList.of(&.{.clock}) };
    try std.testing.expect(!clock_only.needsMango());
    try std.testing.expect(!(Bar{ .enabled = false }).needsMango());
    const title_right = Bar{ .left = .{}, .center = .{}, .right = ModuleList.of(&.{.title}) };
    try std.testing.expect(title_right.needsMango());
}
