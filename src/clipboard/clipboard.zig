// SPDX-License-Identifier: GPL-3.0-or-later
//! The clipboard history as the shell runs it: follows `[clipboard]`, keeps
//! the history while enabled (and nothing while off), logs what it stores,
//! and saves the starred entries when `persist_starred` is on. Wayland and
//! the pipes are the loop source's part (`loop/clipboard_source.zig`).

const std = @import("std");
const schema = @import("../config/schema.zig");
const Kind = @import("mime.zig").Kind;
const history_module = @import("history.zig");
const History = history_module.History;
const Entry = history_module.Entry;
const starred_store = @import("starred_store.zig");

/// Characters of text shown per entry in `clipboard list`; shorter than the
/// panel's preview so a full history fits in one reply.
const list_preview_chars = 60;

/// Where the starred entries are kept.
pub const Environment = struct {
    /// `$XDG_STATE_HOME`.
    state_home: ?[]const u8 = null,
    /// `$HOME`, the fallback.
    home: ?[]const u8 = null,
};

/// The history and its settings.
pub const Clipboard = struct {
    io: std.Io,
    allocator: std.mem.Allocator,
    environment: Environment,
    settings: schema.Clipboard = .{},
    /// Null while the clipboard is off.
    history: ?History = null,

    /// A disabled clipboard; `sync` turns it on. `allocator` owns the
    /// history.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: Environment) Clipboard {
        return .{ .io = io, .allocator = allocator, .environment = environment };
    }

    /// Follows `[clipboard]`: turning it on loads the starred entries,
    /// turning it off forgets the history.
    pub fn sync(self: *Clipboard, config: *const schema.Config) void {
        self.settings = config.clipboard;
        if (!self.settings.enabled) return self.close();
        if (self.history) |*history| {
            history.setMaxEntries(self.settings.max_entries);
            return;
        }
        self.history = History.init(self.allocator, self.settings.max_entries);
        self.loadStarred();
    }

    /// Forgets the history. Starred entries stay on disk.
    pub fn close(self: *Clipboard) void {
        if (self.history) |*history| history.deinit();
        self.history = null;
    }

    /// True while `[clipboard] enabled` is on.
    pub fn isEnabled(self: *const Clipboard) bool {
        return self.history != null;
    }

    /// Stores a selection that was read, taking ownership of `bytes`
    /// (allocated with the clipboard's allocator).
    pub fn store(self: *Clipboard, kind: Kind, bytes: []u8) void {
        const history = if (self.history) |*history| history else return self.allocator.free(bytes);
        const length = bytes.len;
        history.addOwned(kind, bytes) catch |err| {
            std.log.warn("clipboard: cannot store: {s}", .{@errorName(err)});
            return;
        };
        std.log.info("clipboard: stored {s} {d}B", .{ @tagName(kind), length });
        // A starred entry that moved to the front changes the saved order.
        if (history.get(0).?.starred) self.saveStarred();
    }

    /// The entry at `index` (0 is the newest), or null.
    pub fn entry(self: *const Clipboard, index: usize) ?*const Entry {
        const history = if (self.history) |*history| history else return null;
        return history.get(index);
    }

    /// Moves the entry at `index` to the front after it was copied again.
    pub fn markCopied(self: *Clipboard, index: usize) void {
        const history = if (self.history) |*history| history else return;
        history.moveToFront(index);
        if (history.get(0).?.starred) self.saveStarred();
    }

    /// Stars or unstars the entry at `index`. False when out of range.
    pub fn toggleStar(self: *Clipboard, index: usize) bool {
        const history = if (self.history) |*history| history else return false;
        if (!history.toggleStar(index)) return false;
        self.saveStarred();
        return true;
    }

    /// Removes the entry at `index`. False when out of range.
    pub fn remove(self: *Clipboard, index: usize) bool {
        const history = if (self.history) |*history| history else return false;
        const was_starred = (history.get(index) orelse return false).starred;
        _ = history.remove(index);
        if (was_starred) self.saveStarred();
        return true;
    }

    /// Removes every unstarred entry.
    pub fn clear(self: *Clipboard) void {
        if (self.history) |*history| history.clear();
    }

    /// Writes one line per entry (`<index> <kind> <preview>`), stopping
    /// before the text would pass `max_bytes`.
    pub fn writeList(self: *const Clipboard, writer: *std.Io.Writer, max_bytes: usize) !void {
        const history = if (self.history) |*history| history else return;
        var written: usize = 0;
        var line_buffer: [list_preview_chars * 4 + 64]u8 = undefined;
        for (history.entries.items, 0..) |*item, index| {
            var preview_buffer: [list_preview_chars * 4]u8 = undefined;
            const shown = history_module.preview(item, &preview_buffer, list_preview_chars);
            const line = try std.fmt.bufPrint(&line_buffer, "{d} {s} {s}\n", .{ index, @tagName(item.kind), shown });
            if (written + line.len > max_bytes) return;
            try writer.writeAll(line);
            written += line.len;
        }
    }

    fn statePath(self: *const Clipboard, buffer: []u8) ?[]const u8 {
        return starred_store.directoryPath(buffer, self.environment.state_home, self.environment.home);
    }

    fn loadStarred(self: *Clipboard) void {
        if (!self.settings.persist_starred) return;
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = self.statePath(&buffer) orelse return;
        starred_store.load(self.io, self.allocator, path, &self.history.?) catch |err| {
            std.log.warn("clipboard: cannot load starred entries: {s}", .{@errorName(err)});
        };
    }

    fn saveStarred(self: *Clipboard) void {
        if (!self.settings.persist_starred) return;
        const history = if (self.history) |*history| history else return;
        var buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = self.statePath(&buffer) orelse return;
        starred_store.save(self.io, self.allocator, path, history) catch |err| {
            std.log.warn("clipboard: cannot save starred entries: {s}", .{@errorName(err)});
        };
    }
};

const testing = std.testing;

fn enabledConfig() schema.Config {
    var config = schema.Config{};
    config.clipboard.enabled = true;
    return config;
}

test "off keeps nothing" {
    var clipboard = Clipboard.init(testing.io, testing.allocator, .{});
    defer clipboard.close();
    clipboard.sync(&schema.Config{});
    clipboard.store(.text, try testing.allocator.dupe(u8, "x"));
    try testing.expect(!clipboard.isEnabled());
    try testing.expectEqual(@as(?*const Entry, null), clipboard.entry(0));
}

test "the list shows index, kind and preview" {
    var clipboard = Clipboard.init(testing.io, testing.allocator, .{});
    defer clipboard.close();
    var config = enabledConfig();
    config.clipboard.persist_starred = false;
    clipboard.sync(&config);
    clipboard.store(.text, try testing.allocator.dupe(u8, "hello"));
    clipboard.store(.image, try testing.allocator.dupe(u8, "png"));
    var text: std.Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    try clipboard.writeList(&text.writer, 1000);
    try testing.expectEqualStrings("0 image image 3B\n1 text hello\n", text.written());
    text.clearRetainingCapacity();
    try clipboard.writeList(&text.writer, 20);
    try testing.expectEqualStrings("0 image image 3B\n", text.written());
}

test "a star survives turning the clipboard off and on" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const state_home = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}/state", .{tmp.sub_path});

    var clipboard = Clipboard.init(testing.io, testing.allocator, .{ .state_home = state_home });
    defer clipboard.close();
    const config = enabledConfig();
    clipboard.sync(&config);
    clipboard.store(.text, try testing.allocator.dupe(u8, "keep"));
    clipboard.store(.text, try testing.allocator.dupe(u8, "drop"));
    try testing.expect(clipboard.toggleStar(1));
    clipboard.close();
    clipboard.sync(&config);
    try testing.expectEqualStrings("keep", clipboard.entry(0).?.bytes);
    try testing.expectEqual(@as(?*const Entry, null), clipboard.entry(1));
}

test "nothing is written when persist_starred is off" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const state_home = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}/state", .{tmp.sub_path});

    var clipboard = Clipboard.init(testing.io, testing.allocator, .{ .state_home = state_home });
    defer clipboard.close();
    var config = enabledConfig();
    config.clipboard.persist_starred = false;
    clipboard.sync(&config);
    clipboard.store(.text, try testing.allocator.dupe(u8, "star"));
    _ = clipboard.toggleStar(0);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "state", .{}));
}
