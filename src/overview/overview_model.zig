// SPDX-License-Identifier: GPL-3.0-or-later
//! The overview's behaviour: opening and closing on the `overview`
//! commands, the selected cell and window, and turning keys and clicks into
//! a new selection, a tag to show, a window to focus or a close. It does no
//! I/O: the caller fills `contents` from Mango before opening and sends the
//! switch the model hands back. While `[overview] enabled` is false it never
//! opens.

const std = @import("std");
const schema = @import("../config/schema.zig");
const overview_contents = @import("overview_contents.zig");
const overview_layout = @import("overview_layout.zig");
const overview_painter = @import("overview_painter.zig");

const Contents = overview_contents.Contents;
const tag_count = overview_contents.tag_count;
pub const View = overview_painter.View;

/// What an `overview` command did.
pub const CommandResult = enum { done, disabled };

/// The three `overview` commands.
pub const Verb = enum { toggle, show, hide };

/// What the pointer did on the overview's surface.
pub const PointerInput = union(enum) {
    hover: overview_layout.Hit,
    press: overview_layout.Hit,
};

/// What a key or click led to, for the caller.
pub const Outcome = struct {
    /// The panel must be shown the overview again.
    changed: bool = false,
    /// Show this tag (1-based); the overview has closed.
    view_tag: ?u8 = null,
    /// Then focus the window with this Mango id.
    focus: ?u32 = null,
};

/// The `XKB_KEY_*` symbols the overview reacts to.
pub const symbols = struct {
    pub const escape: u32 = 0xff1b;
    pub const return_key: u32 = 0xff0d;
    pub const keypad_enter: u32 = 0xff8d;
    pub const left: u32 = 0xff51;
    pub const up: u32 = 0xff52;
    pub const right: u32 = 0xff53;
    pub const down: u32 = 0xff54;
    pub const tab: u32 = 0xff09;
    pub const shift_tab: u32 = 0xfe20;
    pub const digit_one: u32 = 0x31;
    pub const digit_nine: u32 = 0x39;
};

/// True for the keys that move the selection; only these repeat while held.
pub fn isMovementKey(symbol: u32) bool {
    return switch (symbol) {
        symbols.left, symbols.up, symbols.right, symbols.down, symbols.tab, symbols.shift_tab => true,
        else => false,
    };
}

/// The overview. Large (it holds the client list) and keeps one address.
pub const OverviewModel = struct {
    settings: schema.Overview = .{},
    /// What is shown; the caller fills it before `command` opens.
    contents: Contents = .{},
    is_open: bool = false,
    /// Index of the selected cell (tag `selected_cell + 1`).
    selected_cell: usize = 0,
    /// Position of the selected window in the selected cell, if any.
    selected_window: ?usize = null,

    /// Takes the `[overview]` settings; turning it off closes it.
    pub fn sync(self: *OverviewModel, config: *const schema.Config) void {
        self.settings = config.overview;
        if (!self.settings.enabled) self.hide();
    }

    /// True when `verb` would open the overview now, so the caller knows
    /// to fetch the contents first.
    pub fn wouldOpen(self: *const OverviewModel, verb: Verb) bool {
        if (!self.settings.enabled or self.is_open) return false;
        return verb != .hide;
    }

    /// Runs one `overview` command. Nothing happens while disabled.
    pub fn command(self: *OverviewModel, verb: Verb) CommandResult {
        if (!self.settings.enabled) return .disabled;
        switch (verb) {
            .show => self.open(),
            .hide => self.hide(),
            .toggle => if (self.is_open) self.hide() else self.open(),
        }
        return .done;
    }

    /// The contents were refilled while open: keeps the selection valid.
    pub fn contentsChanged(self: *OverviewModel) void {
        const position = self.selected_window orelse return;
        if (position >= self.contents.cells[self.selected_cell].count) self.selected_window = null;
    }

    /// What the panel shows, or null while closed. `icons` holds each
    /// client's picture by client list index.
    pub fn view(self: *const OverviewModel, icons: []const ?[]const u8) ?View {
        if (!self.is_open) return null;
        return .{
            .contents = &self.contents,
            .icons = icons,
            .selected_cell = self.selected_cell,
            .selected_window = self.selected_window,
            .columns = self.settings.columns,
            .show_empty = self.settings.show_empty,
        };
    }

    /// Handles one key press or repeat.
    pub fn handleKey(self: *OverviewModel, symbol: u32) Outcome {
        if (!self.is_open) return .{};
        if (symbol >= symbols.digit_one and symbol <= symbols.digit_nine) {
            return self.switchTo(symbol - symbols.digit_one, null);
        }
        const columns = self.columnCount();
        const cell = self.selected_cell;
        return switch (symbol) {
            symbols.escape => self.close(),
            symbols.return_key, symbols.keypad_enter => self.switchTo(cell, self.selected_window),
            symbols.left => self.selectCell(if (cell % columns > 0) cell - 1 else cell),
            symbols.right => self.selectCell(if (cell % columns + 1 < columns and cell + 1 < tag_count) cell + 1 else cell),
            symbols.up => self.selectCell(if (cell >= columns) cell - columns else cell),
            symbols.down => self.selectCell(if (cell + columns < tag_count) cell + columns else cell),
            symbols.tab => self.cycleWindow(true),
            symbols.shift_tab => self.cycleWindow(false),
            else => .{},
        };
    }

    /// Hovering selects a cell or window; clicking one switches to it;
    /// clicking the backdrop closes.
    pub fn handlePointer(self: *OverviewModel, input: PointerInput) Outcome {
        if (!self.is_open) return .{};
        switch (input) {
            .hover => |hit| switch (hit) {
                .cell => |cell| return self.select(cell, null),
                .window => |spot| return self.select(spot.cell, spot.position),
                .outside, .panel => return .{},
            },
            .press => |hit| switch (hit) {
                .cell => |cell| return self.switchTo(cell, null),
                .window => |spot| return self.switchTo(spot.cell, spot.position),
                .outside => return self.close(),
                .panel => return .{},
            },
        }
    }

    /// The compositor closed the surface, so the overview is closed as well.
    pub fn surfaceGone(self: *OverviewModel) void {
        self.hide();
    }

    fn columnCount(self: *const OverviewModel) usize {
        return std.math.clamp(self.settings.columns, 1, tag_count);
    }

    fn selectCell(self: *OverviewModel, cell: usize) Outcome {
        return self.select(cell, null);
    }

    fn select(self: *OverviewModel, cell: usize, window: ?usize) Outcome {
        if (cell == self.selected_cell and window == self.selected_window) return .{};
        self.selected_cell = cell;
        self.selected_window = window;
        return .{ .changed = true };
    }

    // Tab goes to the next window of the selected cell, Shift+Tab to the
    // previous one, wrapping round.
    fn cycleWindow(self: *OverviewModel, forward: bool) Outcome {
        const count = self.contents.cells[self.selected_cell].count;
        if (count == 0) return .{};
        const next = if (self.selected_window) |position|
            (if (forward) (position + 1) % count else (position + count - 1) % count)
        else
            (if (forward) 0 else count - 1);
        return self.select(self.selected_cell, next);
    }

    // Closes and hands back the tag of `cell` to show, and the window at
    // `window` in it to focus.
    fn switchTo(self: *OverviewModel, cell: usize, window: ?usize) Outcome {
        const tag_number: u8 = @intCast(cell + 1);
        var outcome = Outcome{ .changed = true, .view_tag = tag_number };
        if (window) |position| {
            if (position < self.contents.cells[cell].count) outcome.focus = self.contents.windowAt(cell, position).id;
        }
        self.hide();
        std.log.info("overview: view {d}", .{tag_number});
        if (outcome.focus) |id| std.log.info("overview: focus {d}", .{id});
        return outcome;
    }

    fn close(self: *OverviewModel) Outcome {
        self.hide();
        return .{ .changed = true };
    }

    fn open(self: *OverviewModel) void {
        if (self.is_open) return;
        self.is_open = true;
        self.selected_cell = self.contents.firstActiveCell();
        self.selected_window = null;
        std.log.info("overview: open ({d} windows)", .{self.contents.window_count});
    }

    fn hide(self: *OverviewModel) void {
        if (!self.is_open) return;
        self.is_open = false;
        std.log.info("overview: closed", .{});
    }
};

const testing = std.testing;

fn openModel(model: *OverviewModel) !void {
    var config = schema.Config{};
    config.overview.enabled = true;
    model.sync(&config);
    try overview_contents.testContents(&model.contents);
    try testing.expectEqual(CommandResult.done, model.command(.show));
}

test "a disabled overview refuses every command and shows nothing" {
    var model: OverviewModel = .{};
    model.sync(&schema.Config{});
    try testing.expectEqual(CommandResult.disabled, model.command(.show));
    try testing.expectEqual(CommandResult.disabled, model.command(.hide));
    try testing.expect(model.view(&.{}) == null);
    try testing.expect(!model.wouldOpen(.toggle));
}

test "toggle opens on the active tag and closes" {
    var model: OverviewModel = .{};
    try openModel(&model);
    try testing.expect(model.view(&.{}) != null);
    try testing.expectEqual(@as(usize, 0), model.selected_cell);
    try testing.expect(!model.wouldOpen(.show));
    _ = model.command(.toggle);
    try testing.expect(model.view(&.{}) == null);
}

test "arrows move between cells and stop at the edges" {
    var model: OverviewModel = .{};
    try openModel(&model);
    try testing.expect(!model.handleKey(symbols.left).changed);
    try testing.expect(!model.handleKey(symbols.up).changed);
    _ = model.handleKey(symbols.right);
    _ = model.handleKey(symbols.down);
    try testing.expectEqual(@as(usize, 4), model.selected_cell);
    _ = model.handleKey(symbols.right);
    try testing.expect(!model.handleKey(symbols.right).changed);
    _ = model.handleKey(symbols.down);
    try testing.expect(!model.handleKey(symbols.down).changed);
    try testing.expectEqual(@as(usize, 8), model.selected_cell);
}

test "Enter shows the selected tag and focuses the selected window" {
    var model: OverviewModel = .{};
    try openModel(&model);
    _ = model.handleKey(symbols.right);
    const plain = model.handleKey(symbols.return_key);
    try testing.expectEqual(@as(?u8, 2), plain.view_tag);
    try testing.expect(plain.focus == null and !model.is_open);

    _ = model.command(.show);
    _ = model.handleKey(symbols.tab);
    _ = model.handleKey(symbols.tab);
    _ = model.handleKey(symbols.tab);
    try testing.expectEqual(@as(?usize, 0), model.selected_window);
    _ = model.handleKey(symbols.shift_tab);
    const focused = model.handleKey(symbols.return_key);
    try testing.expectEqual(@as(?u8, 1), focused.view_tag);
    try testing.expectEqual(@as(?u32, 4), focused.focus);
}

test "a digit jumps to its tag and Escape only closes" {
    var model: OverviewModel = .{};
    try openModel(&model);
    try testing.expectEqual(@as(?u8, 5), model.handleKey(0x35).view_tag);
    _ = model.command(.show);
    const escaped = model.handleKey(symbols.escape);
    try testing.expect(escaped.changed and escaped.view_tag == null and !model.is_open);
}

test "hover selects, clicks switch or focus, the backdrop closes" {
    var model: OverviewModel = .{};
    try openModel(&model);
    try testing.expect(model.handlePointer(.{ .hover = .{ .cell = 4 } }).changed);
    try testing.expect(!model.handlePointer(.{ .hover = .{ .cell = 4 } }).changed);
    try testing.expect(!model.handlePointer(.{ .press = .panel }).changed);
    const clicked = model.handlePointer(.{ .press = .{ .window = .{ .cell = 4, .position = 1 } } });
    try testing.expectEqual(@as(?u8, 5), clicked.view_tag);
    try testing.expectEqual(@as(?u32, 6), clicked.focus);
    _ = model.command(.show);
    try testing.expectEqual(@as(?u8, 3), model.handlePointer(.{ .press = .{ .cell = 2 } }).view_tag);
    _ = model.command(.show);
    try testing.expect(model.handlePointer(.{ .press = .outside }).changed);
    try testing.expect(!model.is_open);
}

test "a shrunk cell drops a selected window that is gone" {
    var model: OverviewModel = .{};
    try openModel(&model);
    _ = model.handleKey(symbols.shift_tab);
    try testing.expectEqual(@as(?usize, 1), model.selected_window);
    model.contents.cells[0].count = 1;
    model.contentsChanged();
    try testing.expect(model.selected_window == null);
}

test "turning the overview off closes it" {
    var model: OverviewModel = .{};
    try openModel(&model);
    model.sync(&schema.Config{});
    try testing.expect(!model.is_open);
}
