// SPDX-License-Identifier: GPL-3.0-or-later
//! The lock screen on the screen: the session lock, one lock surface per
//! monitor (made for monitors that appear while locked, dropped for ones
//! that go), and the keyboard. Everything is made by `begin` and freed by
//! `unlock`, so an unlocked shell holds none of it. If the shell stops while
//! locked, `deinit` lets go without unlocking: the screen stays locked.

const std = @import("std");
const Screen = @import("../overlays/overlay_screen.zig").Screen;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const theme = @import("../theme.zig");
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const FontLibrary = @import("../text/font_face.zig").FontLibrary;
const font_defaults = @import("../text/defaults.zig");
const schema = @import("../config/schema.zig");
const local_time = @import("../clock/local_time.zig");
const popup_motion = @import("../notifications/popup_motion.zig");
const Animator = @import("../anim/animator.zig").Animator;
const Tween = @import("../anim/tween.zig").Tween;
const durations = @import("../anim/durations.zig");
const easing = @import("../anim/easing.zig");
const monotonic = @import("../anim/monotonic.zig");
const Connection = @import("../wayland/connection.zig").Connection;
const session_lock = @import("../wayland/session_lock.zig");
const SessionLock = session_lock.SessionLock;
const LockSurface = @import("../wayland/lock_surface.zig").LockSurface;
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const keyboard_module = @import("../wayland/keyboard.zig");
const Keyboard = keyboard_module.Keyboard;
const paint_kit = @import("../popout/widgets/paint_kit.zig");
const lock_painter = @import("lock_painter.zig");

pub const View = lock_painter.View;
pub const LockEvent = session_lock.LockEvent;

/// Pixel height of the big time.
const time_pixel_size = 96;

/// One monitor's lock surface and its buffers.
const OutputSurface = struct {
    surface: *LockSurface,
    buffers: BufferPair,

    fn destroy(self: *OutputSurface) void {
        // The surface goes first, so the buffers are no longer shown when freed.
        self.surface.destroy();
        self.buffers.deinit();
    }
};

/// The lock screen's surfaces. Make with `.{}`; free with `deinit` before
/// closing the connection.
pub const Panel = struct {
    /// Draws no icons from the overlay set's own icon font.
    pub const uses_own_icon_font = false;

    allocator: std.mem.Allocator = undefined,
    connection: ?*const Connection = null,
    session: ?*SessionLock = null,
    surfaces: std.ArrayList(OutputSurface) = .empty,
    /// Null when the keyboard could not be opened.
    keyboard: ?*Keyboard = null,
    view: View = .{},
    /// Set when what is shown changed; cleared once every surface shows it.
    dirty: bool = false,
    /// The large font of the time; null when it could not be opened (the
    /// time is then drawn in the normal font).
    time_font: ?*Font = null,
    /// How far the screen has faded in; null once in place (always with
    /// animation off).
    appear: ?Tween = null,
    animator: Animator = .{ .settings = .{}, .surface_name = "lock" },
    /// Animation frames of earlier locks, for the exit log.
    closed_frames: u64 = 0,
    time_buffer: [local_time.buffer_capacity]u8 = undefined,
    date_buffer: [local_time.date_buffer_capacity]u8 = undefined,

    /// Asks the compositor to lock and makes the surfaces and keyboard. No
    /// other surface may hold the keyboard. The answer arrives later through
    /// `takeEvent`.
    pub fn begin(self: *Panel, screen: Screen) !void {
        if (self.session != null) return;
        self.allocator = screen.allocator;
        self.connection = screen.connection;
        self.session = try SessionLock.create(screen.allocator, screen.connection);
        self.animator.settings = screen.animation;
        self.appear = self.animator.start("lock in", 0, 1, durations.lock_in_ms, easing.standard, monotonic.nowMs());
        self.time_font = Font.open(screen.allocator, screen.library, font_defaults.ui_font_family, time_pixel_size) catch |err| blk: {
            std.log.warn("lock: no large font for the time: {s}", .{@errorName(err)});
            break :blk null;
        };
        // From here on the lock is asked for, so a missing surface or
        // keyboard is only logged: the lock must go on (and can be undone).
        self.followOutputs();
        self.keyboard = Keyboard.create(screen.allocator, screen.connection) catch |err| blk: {
            std.log.warn("lock: no keyboard: {s}", .{@errorName(err)});
            break :blk null;
        };
        self.dirty = true;
    }

    /// True from `begin` until the lock is undone.
    pub fn isActive(self: *const Panel) bool {
        return self.session != null;
    }

    /// The compositor's latest answer, or null. After `finished` the lock is
    /// dead, so everything is freed here.
    pub fn takeEvent(self: *Panel) ?LockEvent {
        const session = self.session orelse return null;
        const event = session.takeEvent() orelse return null;
        if (event == .finished) self.teardown(false);
        return event;
    }

    /// Shows `view` on every surface. Null ends the lock: the lock screen's
    /// state only becomes unlocked after a correct password (or when the
    /// compositor already ended the lock, which tore this down). The
    /// surfaces come from `begin`, so `screen` is not needed here.
    pub fn show(self: *Panel, screen: Screen, view: ?View) void {
        _ = screen;
        const shown = view orelse return self.unlock();
        self.view = shown;
        self.dirty = true;
    }

    /// True when `surface` is one of the lock's.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        for (self.surfaces.items) |output_surface| {
            if (output_surface.surface.id() == surface) return true;
        }
        return false;
    }

    fn unlock(self: *Panel) void {
        if (self.session == null) return;
        self.teardown(true);
        std.log.info("lock: unlocked", .{});
    }

    /// Animation frames drawn so far, for the exit log.
    pub fn frameCount(self: *const Panel) u64 {
        return self.closed_frames + self.animator.frames;
    }

    /// Repaints on the next `update`, for a new palette.
    pub fn markDirty(self: *Panel) void {
        self.dirty = true;
    }

    /// Frees everything; while locked the screen stays locked.
    pub fn deinit(self: *Panel) void {
        self.teardown(false);
    }

    fn teardown(self: *Panel, unlock_session: bool) void {
        const session = self.session orelse return;
        if (self.keyboard) |keyboard| keyboard.destroy();
        self.keyboard = null;
        if (self.time_font) |font| font.close();
        self.time_font = null;
        self.appear = null;
        self.closed_frames += self.animator.frames;
        self.animator.frames = 0;
        if (unlock_session) session.unlockAndDestroy() else session.release();
        self.session = null;
        for (self.surfaces.items) |*output_surface| output_surface.destroy();
        self.surfaces.deinit(self.allocator);
        self.surfaces = .empty;
    }

    /// The oldest key event not yet handled, or null.
    pub fn nextKey(self: *Panel) ?keyboard_module.KeyEvent {
        const keyboard = self.keyboard orelse return null;
        return keyboard.nextEvent();
    }

    /// The key repeat timer to poll while locked, or null.
    pub fn repeatFd(self: *const Panel) ?std.posix.fd_t {
        const keyboard = self.keyboard orelse return null;
        return keyboard.repeatFd();
    }

    /// Queues the key repeats that are due; call when `repeatFd` is ready.
    pub fn handleRepeatTimer(self: *Panel) void {
        const keyboard = self.keyboard orelse return;
        keyboard.handleRepeatTimer();
    }

    /// Follows monitor changes and draws the surfaces that need it.
    pub fn update(self: *Panel, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        // Draws no icons; the parameter keeps the overlays' `update` alike.
        _ = icons;
        if (self.session == null) return;
        self.followOutputs();
        const kit = paint_kit.Kit{ .font = font, .icons = null, .big_icons = null, .palette = palette };
        const view = self.viewWithClock();
        var all_drawn = true;
        for (self.surfaces.items) |*output_surface| {
            const surface = output_surface.surface;
            if (!self.dirty and !surface.needs_draw and !surface.frameReady()) continue;
            if (!try self.drawOne(kit, output_surface, view)) all_drawn = false;
        }
        if (all_drawn) self.dirty = false;
    }

    // The view with the current time and date filled in; a time that cannot
    // be read is left out, not shown wrong.
    fn viewWithClock(self: *Panel) View {
        var view = self.view;
        view.time = local_time.formatNow(&self.time_buffer, false) catch "";
        view.date = local_time.formatDateNow(&self.date_buffer) catch "";
        return view;
    }

    // Draws one surface; false when it cannot be drawn yet (no configure, or
    // both buffers still with the compositor).
    fn drawOne(self: *Panel, kit: paint_kit.Kit, output_surface: *OutputSurface, view: View) !bool {
        const surface = output_surface.surface;
        const size = surface.size() orelse return false;
        const buffer = try output_surface.buffers.acquire(size.width, size.height) orelse return false;
        const canvas = buffer.canvas();
        try lock_painter.draw(kit, self.time_font, canvas, view);
        const now = monotonic.nowMs();
        const moving = if (self.appear) |tween| !tween.done(now) else false;
        if (self.appear) |tween| popup_motion.fade(canvas.pixels, tween.valueAt(now));
        if (self.animator.frameDrawn(moving, now)) try surface.requestFrame();
        if (!moving) self.appear = null;
        try surface.present(buffer);
        return true;
    }

    // Drops surfaces whose monitor is gone and adds one for each new monitor.
    fn followOutputs(self: *Panel) void {
        const connection = self.connection orelse return;
        var index: usize = 0;
        while (index < self.surfaces.items.len) {
            if (hasOutput(connection, self.surfaces.items[index].surface.output_name)) {
                index += 1;
                continue;
            }
            var gone = self.surfaces.orderedRemove(index);
            gone.destroy();
        }
        for (0..connection.outputCount()) |output_index| {
            const name = connection.outputGlobalName(output_index).?;
            if (self.hasSurfaceFor(name)) continue;
            self.addSurface(connection, output_index) catch |err| {
                std.log.warn("lock: cannot cover output {d}: {s}", .{ output_index, @errorName(err) });
            };
        }
    }

    fn addSurface(self: *Panel, connection: *const Connection, output_index: usize) !void {
        try self.surfaces.ensureUnusedCapacity(self.allocator, 1);
        const surface = try LockSurface.create(self.allocator, connection, self.session.?, output_index);
        // Lock surfaces cover the whole monitor, so they need no alpha.
        self.surfaces.appendAssumeCapacity(.{ .surface = surface, .buffers = BufferPair.init(self.allocator, connection, .solid) });
        self.dirty = true;
    }

    fn hasSurfaceFor(self: *const Panel, output_name: u32) bool {
        for (self.surfaces.items) |output_surface| {
            if (output_surface.surface.output_name == output_name) return true;
        }
        return false;
    }
};

fn hasOutput(connection: *const Connection, output_name: u32) bool {
    for (0..connection.outputCount()) |index| {
        if (connection.outputGlobalName(index) == output_name) return true;
    }
    return false;
}

test "a new panel is not active and frees nothing" {
    var panel = Panel{};
    defer panel.deinit();
    try std.testing.expect(!panel.isActive());
    try std.testing.expectEqual(@as(?LockEvent, null), panel.takeEvent());
}

// Locking needs a compositor; the headless rig checks it.
test {
    std.testing.refAllDecls(Panel);
}
