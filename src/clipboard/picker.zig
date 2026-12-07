// SPDX-License-Identifier: GPL-3.0-or-later
//! The clipboard panel's behaviour: opening, filtering the history by the
//! search text, turning keys and clicks into a new selection, a star, a
//! delete, a copy or a close, and saying what the panel shows. The history
//! itself belongs to `Clipboard`; the picker keeps only the indexes of the
//! entries it shows, and is refreshed whenever the history changes.

const std = @import("std");
const launcher_state = @import("../launcher/launcher_state.zig");
const history_module = @import("history.zig");
const Entry = history_module.Entry;
const Clipboard = @import("clipboard.zig").Clipboard;
const Thumbnails = @import("thumbnails.zig").Thumbnails;
const picker_layout = @import("picker_layout.zig");
const picker_painter = @import("picker_painter.zig");

pub const View = picker_painter.View;
pub const KeyInput = launcher_state.KeyInput;
pub const Hit = picker_layout.Hit;

/// Most rows shown; older entries are reached by searching.
pub const max_rows = 64;
/// Width of the panel.
const panel_width = 560;
/// Bytes kept per text preview: 200 characters of up to 4 bytes.
const preview_bytes = history_module.preview_chars * 4;
/// What an image entry's text is searched as, so "image" finds images.
const image_word = "image";

/// Symbols the panel reacts to besides the launcher's.
const delete_symbol: u32 = 0xffff;
const letter_s: u32 = 's';

/// What the pointer did on the panel.
pub const PointerInput = union(enum) {
    hover: Hit,
    press: Hit,
};

/// What the owner must do after an input.
pub const Outcome = union(enum) {
    /// Nothing changed.
    none,
    /// The panel must be shown its view again.
    redraw,
    /// Make the history entry at this index the selection again; the panel
    /// is already closed.
    copy: usize,
};

/// The panel's state. Stays at one address once used: the view points into it.
pub const Picker = struct {
    search: launcher_state.State = .{},
    thumbnails: Thumbnails,
    is_open: bool = false,
    /// History indexes of the shown rows, newest first.
    shown: [max_rows]usize = undefined,
    shown_count: usize = 0,
    rows: [max_rows]picker_painter.RowView = undefined,
    previews: [max_rows][preview_bytes]u8 = undefined,

    /// A closed picker; `allocator` owns the thumbnails.
    pub fn init(allocator: std.mem.Allocator) Picker {
        return .{ .thumbnails = Thumbnails.init(allocator) };
    }

    /// Hides the panel and frees the thumbnails.
    pub fn deinit(self: *Picker) void {
        self.hide();
        self.thumbnails.deinit();
    }

    /// What the panel shows, or null while closed.
    pub fn view(self: *const Picker) ?View {
        if (!self.is_open) return null;
        return .{
            .query = self.search.query(),
            .rows = self.rows[0..self.shown_count],
            .selected = self.search.selected,
            .panel_width = panel_width,
        };
    }

    /// Shows the panel with an empty search.
    pub fn open(self: *Picker, clipboard: *const Clipboard) void {
        if (self.is_open) return;
        self.search.reset();
        self.is_open = true;
        self.refresh(clipboard);
        const entries = if (clipboard.history) |history| history.count() else 0;
        std.log.info("clipboard: open ({d} entries)", .{entries});
    }

    /// Hides the panel; it keeps no pictures while closed.
    pub fn hide(self: *Picker) void {
        if (!self.is_open) return;
        self.is_open = false;
        self.search.reset();
        self.thumbnails.clear();
        std.log.info("clipboard: closed", .{});
    }

    /// Builds the rows again from the history and the search text, keeping
    /// the selection among them. Call after the history changed.
    pub fn refresh(self: *Picker, clipboard: *const Clipboard) void {
        self.shown_count = 0;
        const history = clipboard.history orelse return;
        for (history.entries.items, 0..) |*entry, index| {
            if (self.shown_count == max_rows) break;
            if (!matches(entry, self.search.query())) continue;
            self.shown[self.shown_count] = index;
            self.rows[self.shown_count] = self.rowFor(entry, self.shown_count);
            self.shown_count += 1;
        }
        self.search.setRowCount(self.shown_count);
    }

    /// Handles one key press or repeat while open.
    pub fn handleKey(self: *Picker, clipboard: *Clipboard, key: KeyInput) Outcome {
        if (!self.is_open) return .none;
        if (key.symbol == delete_symbol) return self.removeSelected(clipboard);
        if (key.ctrl and key.symbol == letter_s) return self.toggleSelectedStar(clipboard);
        switch (self.search.handleKey(key)) {
            .none => return .none,
            .selection_moved => {},
            .query_changed => self.refresh(clipboard),
            .activate => return self.copySelected(),
            .close => self.hide(),
        }
        return .redraw;
    }

    /// Hovering a row selects it; clicking a row copies it, its star stars
    /// it, its cross deletes it, and the backdrop closes.
    pub fn handlePointer(self: *Picker, clipboard: *Clipboard, input: PointerInput) Outcome {
        if (!self.is_open) return .none;
        switch (input) {
            .hover => |hit| return self.hover(hit),
            .press => |hit| return self.press(clipboard, hit),
        }
    }

    fn hover(self: *Picker, hit: Hit) Outcome {
        const index = switch (hit) {
            .row, .star, .delete => |index| index,
            .outside, .panel => return .none,
        };
        return if (self.search.select(index)) .redraw else .none;
    }

    fn press(self: *Picker, clipboard: *Clipboard, hit: Hit) Outcome {
        switch (hit) {
            .row => |index| {
                _ = self.search.select(index);
                return self.copySelected();
            },
            .star => |index| {
                _ = self.search.select(index);
                return self.toggleSelectedStar(clipboard);
            },
            .delete => |index| {
                _ = self.search.select(index);
                return self.removeSelected(clipboard);
            },
            .outside => {
                self.hide();
                return .redraw;
            },
            .panel => return .none,
        }
    }

    fn copySelected(self: *Picker) Outcome {
        if (self.shown_count == 0) return .none;
        const index = self.shown[self.search.selected];
        self.hide();
        return .{ .copy = index };
    }

    fn toggleSelectedStar(self: *Picker, clipboard: *Clipboard) Outcome {
        if (self.shown_count == 0) return .none;
        _ = clipboard.toggleStar(self.shown[self.search.selected]);
        self.refresh(clipboard);
        return .redraw;
    }

    fn removeSelected(self: *Picker, clipboard: *Clipboard) Outcome {
        if (self.shown_count == 0) return .none;
        _ = clipboard.remove(self.shown[self.search.selected]);
        self.refresh(clipboard);
        return .redraw;
    }

    fn rowFor(self: *Picker, entry: *const Entry, slot: usize) picker_painter.RowView {
        const text = history_module.preview(entry, &self.previews[slot], history_module.preview_chars);
        const thumbnail = if (entry.kind == .image) self.thumbnails.get(entry.contentHash(), entry.bytes) else null;
        return .{ .text = text, .starred = entry.starred, .thumbnail = thumbnail };
    }
};

/// True when `entry` fits the search `query` (empty fits all): text
/// entries contain it, image entries are found by the word "image". Case
/// is ignored.
pub fn matches(entry: *const Entry, query: []const u8) bool {
    if (query.len == 0) return true;
    const haystack = if (entry.kind == .image) image_word else entry.bytes;
    return std.ascii.findIgnoreCase(haystack, query) != null;
}

const testing = std.testing;
const schema = @import("../config/schema.zig");
const symbols = launcher_state.symbols;

fn filledClipboard() !Clipboard {
    var clipboard = Clipboard.init(testing.io, testing.allocator, .{});
    var config = schema.Config{};
    config.clipboard.enabled = true;
    config.clipboard.persist_starred = false;
    clipboard.sync(&config);
    clipboard.store(.text, try testing.allocator.dupe(u8, "alpha one"));
    clipboard.store(.text, try testing.allocator.dupe(u8, "beta two"));
    clipboard.store(.text, try testing.allocator.dupe(u8, "alpha three"));
    return clipboard;
}

test "typing filters the rows and enter copies the selected history index" {
    var clipboard = try filledClipboard();
    defer clipboard.close();
    var picker = Picker.init(testing.allocator);
    defer picker.deinit();
    picker.open(&clipboard);
    try testing.expectEqual(@as(usize, 3), picker.view().?.rows.len);
    for ("alpha") |letter| {
        const text = [_]u8{letter};
        _ = picker.handleKey(&clipboard, .{ .symbol = letter, .text = &text });
    }
    try testing.expectEqual(@as(usize, 2), picker.view().?.rows.len);
    try testing.expectEqual(Outcome.redraw, picker.handleKey(&clipboard, .{ .symbol = symbols.down }));
    // The second match is "alpha one", which is history index 2.
    try testing.expectEqual(Outcome{ .copy = 2 }, picker.handleKey(&clipboard, .{ .symbol = symbols.return_key }));
    try testing.expect(picker.view() == null);
}

test "ctrl+s stars, delete removes and escape closes" {
    var clipboard = try filledClipboard();
    defer clipboard.close();
    var picker = Picker.init(testing.allocator);
    defer picker.deinit();
    picker.open(&clipboard);
    _ = picker.handleKey(&clipboard, .{ .symbol = letter_s, .ctrl = true });
    try testing.expect(clipboard.entry(0).?.starred);
    try testing.expect(picker.view().?.rows[0].starred);
    _ = picker.handleKey(&clipboard, .{ .symbol = delete_symbol });
    try testing.expectEqual(@as(usize, 2), picker.view().?.rows.len);
    try testing.expectEqualStrings("beta two", picker.view().?.rows[0].text);
    _ = picker.handleKey(&clipboard, .{ .symbol = symbols.escape });
    try testing.expect(picker.view() == null);
}

test "pointer: hover selects, clicks copy, star, delete or close" {
    var clipboard = try filledClipboard();
    defer clipboard.close();
    var picker = Picker.init(testing.allocator);
    defer picker.deinit();
    picker.open(&clipboard);
    try testing.expectEqual(Outcome.redraw, picker.handlePointer(&clipboard, .{ .hover = .{ .row = 1 } }));
    try testing.expectEqual(Outcome.none, picker.handlePointer(&clipboard, .{ .press = .panel }));
    _ = picker.handlePointer(&clipboard, .{ .press = .{ .star = 1 } });
    try testing.expect(clipboard.entry(1).?.starred);
    _ = picker.handlePointer(&clipboard, .{ .press = .{ .delete = 2 } });
    try testing.expectEqual(@as(usize, 2), picker.view().?.rows.len);
    try testing.expectEqual(Outcome{ .copy = 1 }, picker.handlePointer(&clipboard, .{ .press = .{ .row = 1 } }));
    picker.open(&clipboard);
    try testing.expectEqual(Outcome.redraw, picker.handlePointer(&clipboard, .{ .press = .outside }));
    try testing.expect(!picker.is_open);
}

test "an image entry is found by the word image and gets a thumbnail" {
    var clipboard = try filledClipboard();
    defer clipboard.close();
    clipboard.store(.image, try testing.allocator.dupe(u8, &@import("../image/png.zig").test_png));
    var picker = Picker.init(testing.allocator);
    defer picker.deinit();
    picker.open(&clipboard);
    try testing.expect(picker.view().?.rows[0].thumbnail != null);
    for ("img") |_| _ = picker.handleKey(&clipboard, .{ .symbol = 'x', .text = "x" });
    try testing.expectEqual(@as(usize, 0), picker.view().?.rows.len);
    picker.search.reset();
    for ("IMAGE") |letter| _ = picker.handleKey(&clipboard, .{ .symbol = letter, .text = &[_]u8{letter} });
    try testing.expectEqual(@as(usize, 1), picker.view().?.rows.len);
}
