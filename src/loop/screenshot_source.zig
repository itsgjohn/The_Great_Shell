// SPDX-License-Identifier: GPL-3.0-or-later
//! Hooks the screenshot tool into the loop: answers `screenshot ...`,
//! freezes the screen and shows the selection overlay, takes its keys and
//! pointer input, saves pictures, then copies them (through the clipboard history when it
//! is on, else through a selection of its own) and announces them with a
//! notification. Off (`[screenshot] enabled = false`): the verbs reply
//! `disabled` and nothing is bound.

const std = @import("std");
const linux = std.os.linux;
const posix = std.posix;
const schema = @import("../config/schema.zig");
const BarSet = @import("../bar/bar_set.zig").BarSet;
const Connection = @import("../wayland/connection.zig").Connection;
const screen_capture = @import("../wayland/screen_capture.zig");
const protocol = @import("../ipc/protocol.zig");
const poll_slot = @import("poll_slot.zig");
const screenshot_tool = @import("../screenshot/screenshot_tool.zig");
const image_selection = @import("../screenshot/image_selection.zig");
const ClipboardSource = @import("clipboard_source.zig").ClipboardSource;
const notification_source = @import("notification_source.zig");
const NotificationSource = notification_source.NotificationSource;
const notification_module = @import("../notifications/notification.zig");
const KeyEvent = @import("../wayland/keyboard.zig").KeyEvent;
const PointerEvent = @import("../wayland/pointer.zig").PointerEvent;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const left_button = @import("../bar/pointer_router.zig").left_button;
const MangoState = @import("../mango/mango_state.zig").MangoState;
const selection = @import("../screenshot/selection.zig");
const session_module = @import("../screenshot/screenshot_session.zig");
const Session = session_module.Session;
const window_fetch = @import("../screenshot/window_fetch.zig");

const log = std.log.scoped(.screenshot);

const usage_reply = "err usage: screenshot region|output|window [--now [<output>]]\n";
const disabled_reply = "disabled\n";
const ok_reply = "ok\n";
const already_open_reply = "err already open\n";
const no_windows_reply = "err no window geometry\n";
const now_needs_output_reply = "err --now works only with output\n";
const no_output_reply = "err no such output\n";
const unsupported_reply = "err the compositor cannot capture outputs\n";
const now_flag = "--now";

const notification_app = "Screenshot";
const notification_summary = "Screenshot saved";
const open_folder_label = "Open folder";
/// The program "Open folder" runs; the action is offered only when found.
const folder_opener = "xdg-open";

/// The `screenshot` modes.
const Mode = selection.Mode;

/// What the tool learnt from the environment at start.
pub const Environment = struct {
    /// Expands a `~` in `[screenshot] directory`.
    home: ?[]const u8 = null,
    /// `$PATH`, to see whether "Open folder" can work.
    path: ?[]const u8 = null,
    /// Mango's socket, for window mode; null when Mango did not say.
    mango_path: ?[]const u8 = null,
};

/// The words of a `screenshot` command line after the command itself.
pub const Words = struct {
    mode: ?[]const u8 = null,
    flag: ?[]const u8 = null,
    output: ?[]const u8 = null,
};

/// The screenshot tool as a loop source (see `sources.zig`).
pub const ScreenshotSource = struct {
    /// One slot per paste of the tool's own selection.
    pub const slot_count = image_selection.max_senders;

    io: std.Io,
    allocator: std.mem.Allocator,
    environment: Environment,
    connection: ?*const Connection = null,
    settings: schema.Screenshot = .{},
    /// Saved but not yet copied and announced; see `share`.
    pending: ?screenshot_tool.Saved = null,
    /// The clipboard copy while the clipboard history is off.
    selection: image_selection.ImageSelection,
    /// The open screenshot: frozen pictures and what is being chosen.
    session: ?Session = null,
    reply_buffer: [protocol.max_reply_length]u8 = undefined,

    /// A closed source; `attach` and `sync` set it up.
    pub fn init(io: std.Io, allocator: std.mem.Allocator, environment: Environment) ScreenshotSource {
        return .{ .io = io, .allocator = allocator, .environment = environment, .selection = .init(allocator) };
    }

    /// Gives the source the compositor connection, before the first `sync`.
    pub fn attach(self: *ScreenshotSource, connection: *const Connection) void {
        self.connection = connection;
    }

    /// Follows `[screenshot]`; turned off, it lets go of everything.
    pub fn sync(self: *ScreenshotSource, config: *const schema.Config) void {
        self.settings = config.screenshot;
        if (!self.settings.enabled) self.close();
    }

    /// Drops an open screenshot and a picture not yet shared, and lets go
    /// of the selection. The loop shows the bars afterwards, which hides
    /// the overlay.
    pub fn close(self: *ScreenshotSource) void {
        if (self.session) |*session| session.deinit(self.allocator);
        self.session = null;
        if (self.pending) |*saved| saved.deinit(self.allocator);
        self.pending = null;
        self.selection.close();
    }

    /// The pipes of pastes being served.
    pub fn setPollFds(self: *ScreenshotSource, slots: *[slot_count]posix.pollfd) i32 {
        for (slots) |*slot| slot.* = poll_slot.empty;
        self.selection.setPollFds(slots);
        return poll_slot.wait_forever;
    }

    /// Writes to the pastes that have room. Never changes the bars.
    pub fn process(self: *ScreenshotSource, slots: *const [slot_count]posix.pollfd) bool {
        self.selection.process(slots);
        return false;
    }

    /// Shows the open screenshot's overlay, or hides it.
    pub fn show(self: *const ScreenshotSource, bars: *BarSet) void {
        if (self.session) |*session| {
            bars.overlays.showScreenshot(bars.allocator, bars.connection, session);
            return;
        }
        var ids: [selection.max_outputs]?SurfaceId = undefined;
        for (bars.overlays.screenshot.surfaceIds(&ids)) |id| bars.pointer.releaseFrom(id);
        bars.overlays.showScreenshot(bars.allocator, bars.connection, null);
    }

    /// Takes the pastes of the tool's own selection asked for meanwhile.
    pub fn followCompositor(self: *ScreenshotSource) void {
        self.selection.followCompositor();
    }

    /// Runs `screenshot <words>` and returns the reply line. `focused` is
    /// the focused output's name, when known; `watched` the bars' Mango
    /// state, if they follow Mango. Show the bars afterwards.
    pub fn reply(self: *ScreenshotSource, words: Words, focused: ?[]const u8, watched: ?*const MangoState) []const u8 {
        const mode = std.meta.stringToEnum(Mode, words.mode orelse return usage_reply) orelse return usage_reply;
        if (!self.settings.enabled) return disabled_reply;
        const flag = words.flag orelse return self.open(mode, focused, watched);
        if (!std.mem.eql(u8, flag, now_flag)) return usage_reply;
        if (mode != .output) return now_needs_output_reply;
        return self.saveNow(words.output, focused);
    }

    // Captures and saves an output with no UI; the picture waits for `share`.
    fn saveNow(self: *ScreenshotSource, wanted: ?[]const u8, focused: ?[]const u8) []const u8 {
        const connection = self.connection orelse return unsupported_reply;
        const capture_protocol = screen_capture.availableProtocol(connection) orelse return unsupported_reply;
        const index = screenshot_tool.findOutput(connection, wanted, focused) orelse return no_output_reply;
        log.info("screenshot: capture over {s}", .{capture_protocol.name()});
        const saved = screenshot_tool.saveOutputNow(self.io, self.allocator, connection, index, &self.settings, self.environment.home) catch |err| {
            log.warn("screenshot: failed: {s}", .{@errorName(err)});
            return protocol.errorReply(&self.reply_buffer, @errorName(err)) catch unsupported_reply;
        };
        self.keepPending(saved);
        const file = self.pending.?.file();
        return std.fmt.bufPrint(&self.reply_buffer, "{s}\n", .{file}) catch unsupported_reply;
    }

    // Freezes every output and starts choosing on them.
    fn open(self: *ScreenshotSource, mode: Mode, focused: ?[]const u8, watched: ?*const MangoState) []const u8 {
        if (self.session != null) return already_open_reply;
        const connection = self.connection orelse return unsupported_reply;
        _ = screen_capture.availableProtocol(connection) orelse return unsupported_reply;
        var pictures: [selection.max_outputs]screen_capture.Picture = undefined;
        const count = screenshot_tool.captureAll(self.allocator, connection, &pictures) catch |err| {
            log.warn("screenshot: failed: {s}", .{@errorName(err)});
            return protocol.errorReply(&self.reply_buffer, @errorName(err)) catch unsupported_reply;
        };
        const keyboard_output = screenshot_tool.findOutput(connection, null, focused) orelse 0;
        self.session = Session.init(pictures[0..count], mode, keyboard_output);
        const session = &self.session.?;
        if (self.environment.mango_path) |path| {
            var names: [selection.max_outputs][]const u8 = undefined;
            window_fetch.offerWindows(self.io, self.allocator, path, watched, screenshot_tool.outputNames(connection, &names), &session.selection);
        }
        if (mode == .window and !session.selection.hasWindows()) {
            self.close();
            return no_windows_reply;
        }
        log.info("screenshot: open {s} ({d} windows)", .{ @tagName(mode), session.selection.window_count });
        return ok_reply;
    }

    /// Handles one key event of the overlay; shows the bars what changed.
    pub fn handleKey(self: *ScreenshotSource, event: KeyEvent, bars: *BarSet) void {
        const key = switch (event) {
            .key => |key| key,
            .enter, .leave => return,
        };
        const session = if (self.session) |*open_session| open_session else return;
        self.follow(session.handleKey(key), bars);
    }

    /// Handles a pointer event when the pointer is over the overlay
    /// (`bars.pointer` has already followed it).
    pub fn handlePointer(self: *ScreenshotSource, event: PointerEvent, bars: *BarSet) void {
        const session = if (self.session) |*open_session| open_session else return;
        const surface = bars.pointer.surface orelse return;
        const output = bars.overlays.screenshot.outputOf(surface) orelse return;
        for (0..session.picture_count) |index| {
            if (bars.overlays.screenshot.surfaceSize(index)) |size| session.setSurfaceSize(index, size);
        }
        const x = bars.pointer.x;
        const y = bars.pointer.y;
        const response = switch (event) {
            .enter, .motion => session.pointerMotion(output, x, y),
            .button => |button| if (button.code != left_button)
                session_module.Response{}
            else if (button.pressed)
                session.pointerPress(output, x, y)
            else
                session.pointerRelease(),
            .leave, .axis => session_module.Response{},
        };
        self.follow(response, bars);
    }

    /// The compositor removed an overlay surface: cancel.
    pub fn surfaceGone(self: *ScreenshotSource, bars: *BarSet) void {
        if (self.session == null) return;
        self.follow(.{ .finish = .cancel }, bars);
    }

    // Redraws, cancels or saves as the session answered.
    fn follow(self: *ScreenshotSource, response: session_module.Response, bars: *BarSet) void {
        switch (response.finish) {
            .none => if (response.changed) self.show(bars),
            .cancel => {
                log.info("screenshot: cancelled", .{});
                self.endSession(bars);
            },
            .save => self.saveChosen(bars),
        }
    }

    // The overlay goes before the session it borrows.
    fn endSession(self: *ScreenshotSource, bars: *BarSet) void {
        var session = self.session orelse return;
        self.session = null;
        self.show(bars);
        session.deinit(self.allocator);
    }

    fn saveChosen(self: *ScreenshotSource, bars: *BarSet) void {
        const session = &self.session.?;
        const rendered = session.render(self.allocator, session_module.markStyle(&bars.palette)) catch |err| {
            log.warn("screenshot: failed: {s}", .{@errorName(err)});
            return self.endSession(bars);
        };
        self.endSession(bars);
        var picture = rendered orelse return;
        defer picture.deinit(self.allocator);
        const saved = screenshot_tool.savePicture(self.io, self.allocator, picture.pixels, picture.width, picture.height, &self.settings, self.environment.home) catch |err| {
            log.warn("screenshot: failed: {s}", .{@errorName(err)});
            return;
        };
        self.keepPending(saved);
    }

    fn keepPending(self: *ScreenshotSource, saved: screenshot_tool.Saved) void {
        if (self.pending) |*old| old.deinit(self.allocator);
        self.pending = saved;
    }

    /// Copies and announces the picture saved last, as the settings ask,
    /// then frees it. Does nothing when no picture waits.
    pub fn share(self: *ScreenshotSource, clipboard: *ClipboardSource, notifications: *NotificationSource) void {
        var saved = self.pending orelse return;
        self.pending = null;
        defer saved.deinit(self.allocator);
        if (self.settings.copy) self.copy(clipboard, saved.png);
        if (self.settings.notify) self.announce(notifications, &saved);
    }

    // Through the clipboard history when it takes the picture, else alone.
    fn copy(self: *ScreenshotSource, clipboard: *ClipboardSource, png: []const u8) void {
        if (!clipboard.copyImage(png)) {
            const connection = self.connection orelse return;
            self.selection.offer(connection, png) catch |err| {
                log.warn("screenshot: cannot copy: {s}", .{@errorName(err)});
                return;
            };
        }
        log.info("screenshot: copied", .{});
    }

    fn announce(self: *ScreenshotSource, notifications: *NotificationSource, saved: *const screenshot_tool.Saved) void {
        var notification = notification_module.Notification{};
        notification.app_name = .of(notification_app);
        notification.summary = .of(notification_summary);
        notification.body = .of(saved.fileName());
        const can_open = programInPath(self.environment.path, folder_opener);
        if (can_open) notification.addAction(notification_source.open_folder_action, open_folder_label);
        _ = notifications.postInternal(notification, if (can_open) saved.directory() else null);
    }
};

/// True when `name` is an executable file in one of `path`'s folders.
fn programInPath(path: ?[]const u8, name: []const u8) bool {
    var folders = std.mem.tokenizeScalar(u8, path orelse return false, ':');
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    while (folders.next()) |folder| {
        const candidate = std.fmt.bufPrintSentinel(&buffer, "{s}/{s}", .{ folder, name }, 0) catch continue;
        if (linux.access(candidate.ptr, linux.X_OK) == 0) return true;
    }
    return false;
}

test "the verbs answer disabled while off and check their words" {
    var source = ScreenshotSource.init(std.testing.io, std.testing.allocator, .{});
    defer source.close();
    try std.testing.expectEqualStrings(usage_reply, source.reply(.{}, null, null));
    try std.testing.expectEqualStrings(usage_reply, source.reply(.{ .mode = "screen" }, null, null));
    try std.testing.expectEqualStrings(disabled_reply, source.reply(.{ .mode = "output", .flag = now_flag }, null, null));
    try std.testing.expectEqualStrings(disabled_reply, source.reply(.{ .mode = "region" }, null, null));

    var config = schema.Config{};
    config.screenshot.enabled = true;
    source.sync(&config);
    try std.testing.expectEqualStrings(usage_reply, source.reply(.{ .mode = "output", .flag = "--later" }, null, null));
    try std.testing.expectEqualStrings(now_needs_output_reply, source.reply(.{ .mode = "window", .flag = now_flag }, null, null));
    // No compositor in the tests, so there is nothing to capture.
    try std.testing.expectEqualStrings(unsupported_reply, source.reply(.{ .mode = "output", .flag = now_flag }, null, null));
    try std.testing.expectEqualStrings(unsupported_reply, source.reply(.{ .mode = "region" }, null, null));
}

test "a program is found only in the listed folders" {
    try std.testing.expect(programInPath("/nonexistent:/usr/bin:/bin", "sh"));
    try std.testing.expect(!programInPath("/nonexistent", "sh"));
    try std.testing.expect(!programInPath(null, "sh"));
}
