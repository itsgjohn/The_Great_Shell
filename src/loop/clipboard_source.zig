// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the clipboard history into the loop: it binds data-control while
//! `[clipboard]` is on, reads each new selection through a polled pipe,
//! serves pastes of the selection it sets, and answers
//! `clipboard list|clear|copy <index>`. Nothing is bound or stored while off.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const overlay_shows = @import("../overlays/overlay_shows.zig");
const Connection = @import("../wayland/connection.zig").Connection;
const DataControl = @import("../wayland/data_control.zig").DataControl;
const poll_slot = @import("poll_slot.zig");
const monotonic = @import("../anim/monotonic.zig");
const protocol = @import("../ipc/protocol.zig");
const mime = @import("../clipboard/mime.zig");
const clipboard_module = @import("../clipboard/clipboard.zig");
const Clipboard = clipboard_module.Clipboard;
const Receiver = @import("../clipboard/receiver.zig").Receiver;
const Sender = @import("../clipboard/sender.zig").Sender;
const picker_module = @import("../clipboard/picker.zig");
const Picker = picker_module.Picker;
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;

/// Pastes of the shell's selection served at once; more are refused.
const max_senders = 4;
const receiver_slot = 0;
const first_sender_slot = 1;

const usage_reply = "err usage: clipboard toggle|show|hide|list|clear|copy <index>\n";
const ok_reply = "ok\n";
const disabled_reply = "disabled\n";
const no_entry_reply = "err no such entry\n";
const unsupported_reply = "err the compositor has no data-control\n";
const copy_failed_reply = "err cannot set the selection\n";

/// The `clipboard` verbs.
pub const Verb = enum { toggle, show, hide, list, clear, copy };

/// The clipboard as a loop source (see `sources.zig`).
pub const ClipboardSource = struct {
    /// The selection being read, then one per paste being served.
    pub const slot_count = 1 + max_senders;

    allocator: std.mem.Allocator,
    clipboard: Clipboard,
    connection: ?*const Connection = null,
    data_control: ?DataControl = null,
    receiver: ?Receiver = null,
    senders: [max_senders]?Sender = @splat(null),
    /// What the shell's own selection holds, to serve pastes from.
    outgoing: ?[]u8 = null,
    reply_buffer: [protocol.max_reply_length]u8 = undefined,
    /// The history panel; its rows point into it, so the source stays put.
    picker: Picker,
    /// Selections stored so far (wraps), to see that one just arrived.
    stored_count: u32 = 0,

    /// A closed source; `attach` and `sync` set it up.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: clipboard_module.Environment) ClipboardSource {
        return .{ .allocator = allocator, .clipboard = Clipboard.init(io, allocator, environment), .picker = Picker.init(allocator) };
    }

    /// Gives the source the compositor connection, before the first `sync`.
    pub fn attach(self: *ClipboardSource, connection: *const Connection) void {
        self.connection = connection;
    }

    /// Follows `[clipboard]`: binds data-control when turned on, lets go of
    /// everything when turned off.
    pub fn sync(self: *ClipboardSource, config: *const schema.Config) void {
        self.clipboard.sync(config);
        if (!self.clipboard.isEnabled()) {
            self.picker.hide();
            return self.closeWayland();
        }
        if (self.data_control != null) return;
        const connection = self.connection orelse return;
        self.data_control = DataControl.open(self.allocator, connection) catch |err| {
            std.log.warn("clipboard: cannot follow the selection: {s}", .{@errorName(err)});
            return;
        };
        std.log.info("clipboard: following the selection over {s}", .{self.data_control.?.protocolName()});
    }

    /// Lets go of the selection and forgets the history.
    pub fn close(self: *ClipboardSource) void {
        self.picker.deinit();
        self.closeWayland();
        self.clipboard.close();
    }

    fn closeWayland(self: *ClipboardSource) void {
        self.stopReceiving();
        for (&self.senders) |*slot| self.stopSender(slot);
        if (self.outgoing) |bytes| self.allocator.free(bytes);
        self.outgoing = null;
        if (self.data_control) |data_control| data_control.close();
        self.data_control = null;
    }

    /// Takes what the compositor said since the last turn: a new selection
    /// to read, pastes to serve, or the end of the data device.
    pub fn followCompositor(self: *ClipboardSource) void {
        const data_control = self.data_control orelse return;
        if (data_control.isFinished()) {
            std.log.warn("clipboard: the compositor ended the data device", .{});
            return self.closeWayland();
        }
        if (data_control.takeNewSelection()) |offered| self.startReceiving(data_control, offered);
        while (data_control.takeSendFd()) |fd| self.startSender(fd);
    }

    /// The selection pipe while reading, and each paste pipe while writing.
    pub fn setPollFds(self: *ClipboardSource, slots: *[slot_count]posix.pollfd) i32 {
        for (slots) |*slot| slot.* = poll_slot.empty;
        var timeout_ms = poll_slot.wait_forever;
        if (self.receiver) |*receiver| {
            slots[receiver_slot].fd = receiver.fd;
            timeout_ms = receiver.timeoutMs(monotonic.nowMs());
        }
        for (self.senders, 0..) |maybe_sender, index| {
            const sender = maybe_sender orelse continue;
            slots[first_sender_slot + index] = .{ .fd = sender.fd, .events = posix.POLL.OUT, .revents = 0 };
        }
        return timeout_ms;
    }

    /// Reads and writes what the pipes allow. Never changes the bars.
    pub fn process(self: *ClipboardSource, slots: *const [slot_count]posix.pollfd) bool {
        const stored_before = self.stored_count;
        if (self.receiver != null) self.continueReceiving(slots[receiver_slot].revents != 0);
        const stored_now = self.stored_count != stored_before;
        for (&self.senders, 0..) |*slot, index| {
            if (slots[first_sender_slot + index].revents == 0) continue;
            const sender = if (slot.*) |*sender| sender else continue;
            if (sender.writeAvailable() == .done) self.stopSender(slot);
        }
        // New history while the panel is open: its rows must follow.
        if (!stored_now or !self.picker.is_open) return false;
        self.picker.refresh(&self.clipboard);
        return true;
    }

    /// Hands the panel what the history shows (nothing while closed).
    pub fn show(self: *const ClipboardSource, bars: *BarSet) void {
        overlay_shows.showClipboard(bars, self.picker.view());
    }

    /// The compositor closed the panel's surface: mark it closed and hand
    /// the bars the empty view.
    pub fn surfaceGone(self: *ClipboardSource, bars: *BarSet) void {
        self.picker.hide();
        self.show(bars);
    }

    /// Handles one keyboard event. True when the panel must be shown again.
    pub fn handleKey(self: *ClipboardSource, event: KeyEvent) bool {
        const key = switch (event) {
            .key => |key| key,
            .enter, .leave => return false,
        };
        if (key.state == .released) return false;
        const input = picker_module.KeyInput{ .symbol = key.symbol, .text = key.text.slice(), .ctrl = key.modifiers.ctrl };
        return self.finish(self.picker.handleKey(&self.clipboard, input));
    }

    /// Handles what the pointer did on the panel. True when it must be
    /// shown again.
    pub fn handlePointer(self: *ClipboardSource, input: picker_module.PointerInput) bool {
        return self.finish(self.picker.handlePointer(&self.clipboard, input));
    }

    // A pick copies the entry (the panel has closed itself).
    fn finish(self: *ClipboardSource, outcome: picker_module.Outcome) bool {
        switch (outcome) {
            .none => return false,
            .redraw => return true,
            .copy => |index| {
                _ = self.copy(index);
                return true;
            },
        }
    }

    /// Makes the launcher's calculator answer the selection. Does nothing
    /// while the clipboard is off or when `text` is null.
    pub fn copyCalcResult(self: *ClipboardSource, text: ?[]const u8) void {
        const answer = text orelse return;
        if (!self.clipboard.isEnabled()) return;
        const bytes = self.allocator.dupe(u8, answer) catch return;
        self.storeAndCount(.text, bytes);
        _ = self.copy(0);
    }

    /// Stores a copy of `png` in the history and makes it the selection, for
    /// the screenshot tool. False while the clipboard is off, when the
    /// picture is over `max_entry_bytes`, or when it could not be set.
    pub fn copyImage(self: *ClipboardSource, png: []const u8) bool {
        if (!self.clipboard.isEnabled()) return false;
        if (png.len > self.clipboard.settings.max_entry_bytes) return false;
        const bytes = self.allocator.dupe(u8, png) catch return false;
        self.storeAndCount(.image, bytes);
        return std.mem.eql(u8, self.copy(0), ok_reply);
    }

    fn storeAndCount(self: *ClipboardSource, kind: mime.Kind, bytes: []u8) void {
        self.clipboard.store(kind, bytes);
        self.stored_count +%= 1;
    }

    /// Runs `clipboard <argument> [value]` and returns the reply text.
    pub fn reply(self: *ClipboardSource, argument: ?[]const u8, value: ?[]const u8) []const u8 {
        const verb = std.meta.stringToEnum(Verb, argument orelse return usage_reply) orelse return usage_reply;
        if (!self.clipboard.isEnabled()) return disabled_reply;
        return switch (verb) {
            .show => {
                self.picker.open(&self.clipboard);
                return ok_reply;
            },
            .hide => {
                self.picker.hide();
                return ok_reply;
            },
            .toggle => {
                if (self.picker.is_open) self.picker.hide() else self.picker.open(&self.clipboard);
                return ok_reply;
            },
            .list => self.listReply(),
            .clear => {
                self.clipboard.clear();
                if (self.picker.is_open) self.picker.refresh(&self.clipboard);
                return ok_reply;
            },
            .copy => {
                const index = std.fmt.parseInt(usize, value orelse return usage_reply, 10) catch return usage_reply;
                return self.copy(index);
            },
        };
    }

    /// Makes the entry at `index` the selection again and moves it to the
    /// front. Returns the reply line.
    pub fn copy(self: *ClipboardSource, index: usize) []const u8 {
        const entry = self.clipboard.entry(index) orelse return no_entry_reply;
        const data_control = self.data_control orelse return unsupported_reply;
        const bytes = self.allocator.dupe(u8, entry.bytes) catch return copy_failed_reply;
        data_control.setSelection(mime.offersFor(entry.kind)) catch |err| {
            self.allocator.free(bytes);
            std.log.warn("clipboard: cannot set the selection: {s}", .{@errorName(err)});
            return copy_failed_reply;
        };
        if (self.outgoing) |old| self.allocator.free(old);
        self.outgoing = bytes;
        std.log.info("clipboard: copy {d}", .{index});
        self.clipboard.markCopied(index);
        return ok_reply;
    }

    fn listReply(self: *ClipboardSource) []const u8 {
        var writer = std.Io.Writer.fixed(&self.reply_buffer);
        self.clipboard.writeList(&writer, self.reply_buffer.len) catch return ok_reply;
        // An empty history is plain success: the client prints nothing.
        if (writer.end == 0) return ok_reply;
        return writer.buffered();
    }

    fn startReceiving(self: *ClipboardSource, data_control: DataControl, offered: mime.MimeSet) void {
        // A newer selection replaces one still being read.
        self.stopReceiving();
        const chosen = switch (mime.choose(offered, self.clipboard.settings.images)) {
            .take => |chosen| chosen,
            .skip => |reason| return logSkip(reason),
        };
        var write_fd: linux.fd_t = undefined;
        const max_bytes = self.clipboard.settings.max_entry_bytes;
        var receiver = Receiver.start(mime.kindOf(chosen), max_bytes, monotonic.nowMs(), &write_fd) catch |err| {
            std.log.warn("clipboard: cannot open a pipe: {s}", .{@errorName(err)});
            return;
        };
        // libwayland sends its own copy of the fd, so ours closes at once;
        // the pipe then ends when the owner closes its copy.
        defer _ = linux.close(write_fd);
        data_control.receive(chosen, write_fd) catch {
            receiver.deinit(self.allocator);
            return;
        };
        self.receiver = receiver;
    }

    fn continueReceiving(self: *ClipboardSource, readable: bool) void {
        const receiver = &self.receiver.?;
        if (!readable) {
            if (receiver.isOverdue(monotonic.nowMs())) {
                logSkip(.timeout);
                self.stopReceiving();
            }
            return;
        }
        switch (receiver.readAvailable(self.allocator)) {
            .more => return,
            .done => |bytes| self.storeAndCount(receiver.kind, bytes),
            .failed => |reason| logSkip(reason),
        }
        self.stopReceiving();
    }

    fn stopReceiving(self: *ClipboardSource) void {
        if (self.receiver) |*receiver| receiver.deinit(self.allocator);
        self.receiver = null;
    }

    fn startSender(self: *ClipboardSource, fd: linux.fd_t) void {
        const bytes = self.outgoing orelse {
            _ = linux.close(fd);
            return;
        };
        for (&self.senders) |*slot| {
            if (slot.* != null) continue;
            var sender = Sender.start(self.allocator, fd, bytes) catch |err| {
                std.log.warn("clipboard: cannot serve a paste: {s}", .{@errorName(err)});
                return;
            };
            if (sender.writeAvailable() == .done) return sender.deinit(self.allocator);
            slot.* = sender;
            return;
        }
        std.log.warn("clipboard: too many pastes at once, one refused", .{});
        _ = linux.close(fd);
    }

    fn stopSender(self: *ClipboardSource, slot: *?Sender) void {
        if (slot.*) |*sender| sender.deinit(self.allocator);
        slot.* = null;
    }
};

fn logSkip(reason: mime.SkipReason) void {
    std.log.info("clipboard: skipped {s}", .{@tagName(reason)});
}

test "the commands answer disabled while off and check their words" {
    var source = ClipboardSource.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();
    try std.testing.expectEqualStrings(disabled_reply, source.reply("list", null));
    try std.testing.expectEqualStrings(usage_reply, source.reply("bogus", null));
    try std.testing.expectEqualStrings(usage_reply, source.reply(null, null));
    var config = schema.Config{};
    config.clipboard.enabled = true;
    config.clipboard.persist_starred = false;
    source.sync(&config);
    try std.testing.expectEqualStrings(ok_reply, source.reply("list", null));
    try std.testing.expectEqualStrings(usage_reply, source.reply("copy", "x"));
    try std.testing.expectEqualStrings(no_entry_reply, source.reply("copy", "0"));
    source.clipboard.store(.text, try std.testing.allocator.dupe(u8, "hi"));
    try std.testing.expectEqualStrings("0 text hi\n", source.reply("list", null));
    // No compositor in the tests, so there is nothing to set.
    try std.testing.expectEqualStrings(unsupported_reply, source.reply("copy", "0"));
    try std.testing.expectEqualStrings(ok_reply, source.reply("clear", null));
    try std.testing.expectEqualStrings(ok_reply, source.reply("list", null));
}
