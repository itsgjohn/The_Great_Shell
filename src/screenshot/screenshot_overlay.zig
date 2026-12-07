// SPDX-License-Identifier: GPL-3.0-or-later
//! The screenshot overlay on screen: one overlay layer surface per output,
//! each showing that output's frozen picture, and a keyboard taken by the
//! surface on the focused output. Surfaces, keyboard and the frozen copies
//! at surface size are made on show and freed on hide, so a closed tool
//! holds nothing. What each surface shows comes from the open session.

const std = @import("std");
const Screen = @import("../overlays/overlay_screen.zig").Screen;
const theme = @import("../theme.zig");
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Connection = @import("../wayland/connection.zig").Connection;
const LayerSurface = @import("../wayland/layer_surface.zig").LayerSurface;
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const Keyboard = @import("../wayland/keyboard.zig").Keyboard;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const pointer_gesture = @import("../overlays/pointer_gesture.zig");
const Picture = @import("../wayland/capture_pixels.zig").Picture;
const area = @import("area.zig");
const max_outputs = @import("selection.zig").max_outputs;
const Session = @import("screenshot_session.zig").Session;
const overlay_painter = @import("overlay_painter.zig");

/// Compositor rules can match the overlay by this name.
const namespace = "ryoku-screenshot";
/// Covers the whole output, bar included.
const cover_everything_zone = -1;

/// What the pointer did on one of the overlay's surfaces, in that
/// output's surface pixels, with every surface's size so the session can
/// map surface pixels to picture pixels.
pub const PointerInput = struct {
    output: usize,
    x: f64,
    y: f64,
    action: Action,
    /// Each output's configured surface size; null before its first configure.
    surface_sizes: [max_outputs]?area.Size,

    pub const Action = enum { motion, press, release };
};

/// One output's surface and its frozen picture at the surface's size.
const OutputSurface = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
    /// The frozen picture scaled to the surface, and the same dimmed;
    /// empty until the surface has a size.
    frozen: []u32 = &.{},
    dimmed: []u32 = &.{},
    prepared_size: area.Size = .{ .width = 0, .height = 0 },

    fn destroy(self: *OutputSurface, allocator: std.mem.Allocator) void {
        // The surface goes first, so the buffers are no longer shown when freed.
        self.surface.destroy();
        self.buffers.deinit();
        self.freeFrozen(allocator);
    }

    fn freeFrozen(self: *OutputSurface, allocator: std.mem.Allocator) void {
        allocator.free(self.frozen);
        allocator.free(self.dimmed);
        self.frozen = &.{};
        self.dimmed = &.{};
        self.prepared_size = .{ .width = 0, .height = 0 };
    }
};

/// The overlay's surfaces. Make with `.{}`; free with `deinit` before
/// closing the connection.
pub const Panel = struct {
    /// Draws no icons from the overlay set's own icon font.
    pub const uses_own_icon_font = false;
    /// Takes the keyboard while shown: a keyboard overlay.
    pub const takes_keyboard = true;

    allocator: std.mem.Allocator = undefined,
    /// One per output, in output order; null where a surface failed.
    surfaces: [max_outputs]?OutputSurface = @splat(null),
    surface_count: usize = 0,
    /// Null when the keyboard could not be opened; the pointer still works.
    keyboard: ?*Keyboard = null,
    /// The session shown; null while hidden. Borrowed from the loop source.
    session: ?*const Session = null,
    /// Set when what is shown changed; cleared once every surface shows it.
    dirty: bool = false,
    /// Set when the compositor removed a surface; see `takeCompositorClosed`.
    compositor_closed: bool = false,

    /// Removes the overlay from the screen and frees what it holds.
    pub fn deinit(self: *Panel) void {
        self.close();
    }

    /// Shows `session`, or hides the overlay when it is null. The surfaces
    /// and the keyboard are made on the first show. A surface that cannot
    /// be made is logged and that output stays uncovered.
    pub fn show(self: *Panel, screen: Screen, session: ?*const Session) void {
        const shown = session orelse return self.close();
        self.allocator = screen.allocator;
        self.session = shown;
        self.dirty = true;
        if (self.surface_count > 0) return;
        self.open(screen, shown);
    }

    fn open(self: *Panel, screen: Screen, session: *const Session) void {
        const connection = screen.connection;
        self.surface_count = @min(session.picture_count, connection.outputCount());
        for (0..self.surface_count) |output| {
            const surface = LayerSurface.create(self.allocator, connection, output, .{
                .namespace = namespace,
                .width = 0,
                .height = 0,
                .exclusive_zone = cover_everything_zone,
                .anchors = .{ .top = true, .bottom = true, .left = true, .right = true },
                .layer = .overlay,
                .keyboard = if (output == session.keyboard_output) .exclusive else .none,
            }) catch |err| {
                std.log.warn("screenshot: cannot cover output {d}: {s}", .{ output, @errorName(err) });
                continue;
            };
            // The frozen picture covers the whole output, so no alpha is needed.
            self.surfaces[output] = .{ .surface = surface, .buffers = BufferPair.init(self.allocator, connection, .solid) };
        }
        self.keyboard = Keyboard.create(self.allocator, connection, screen.key_repeat) catch |err| blk: {
            std.log.warn("screenshot: no keyboard: {s}", .{@errorName(err)});
            break :blk null;
        };
    }

    fn close(self: *Panel) void {
        if (self.keyboard) |keyboard| keyboard.destroy();
        self.keyboard = null;
        for (self.surfaces[0..self.surface_count]) |*slot| {
            if (slot.*) |*output_surface| output_surface.destroy(self.allocator);
            slot.* = null;
        }
        self.surface_count = 0;
        self.session = null;
    }

    /// True once after the compositor removed a surface, so the tool can
    /// cancel.
    pub fn takeCompositorClosed(self: *Panel) bool {
        const was_closed = self.compositor_closed;
        self.compositor_closed = false;
        return was_closed;
    }

    /// Animation frames drawn so far, for the exit log: none, as it does
    /// not animate.
    pub fn frameCount(_: *const Panel) u64 {
        return 0;
    }

    /// Repaints on the next `update`, for a new palette.
    pub fn markDirty(self: *Panel) void {
        self.dirty = true;
        for (self.surfaces[0..self.surface_count]) |*slot| {
            if (slot.*) |*output_surface| output_surface.prepared_size = .{ .width = 0, .height = 0 };
        }
    }

    /// The output whose surface is `surface`, or null when it is not ours.
    pub fn outputOf(self: *const Panel, surface: SurfaceId) ?usize {
        for (self.surfaces[0..self.surface_count], 0..) |slot, output| {
            const output_surface = slot orelse continue;
            if (output_surface.surface.id() == surface) return output;
        }
        return null;
    }

    /// True when `surface` is one of the overlay's.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        return self.outputOf(surface) != null;
    }

    /// What the pointer did on the overlay, for the session; null when
    /// the pointer is elsewhere or the gesture means nothing here (only the
    /// left button selects).
    pub fn pointerInput(self: *const Panel, at: pointer_gesture.PointerAt, gesture: pointer_gesture.Gesture) ?PointerInput {
        const output = self.outputOf(at.surface) orelse return null;
        const action: PointerInput.Action = switch (gesture) {
            .hover => .motion,
            .press => |code| if (code == pointer_gesture.left_button) .press else return null,
            .release => |code| if (code == pointer_gesture.left_button) .release else return null,
            .scroll, .leave => return null,
        };
        var sizes: [max_outputs]?area.Size = @splat(null);
        for (0..self.surface_count) |index| sizes[index] = self.surfaceSize(index);
        return .{ .output = output, .x = at.x, .y = at.y, .action = action, .surface_sizes = sizes };
    }

    /// The configured size of `output`'s surface, or null before the first configure.
    pub fn surfaceSize(self: *const Panel, output: usize) ?area.Size {
        if (output >= self.surface_count) return null;
        const output_surface = self.surfaces[output] orelse return null;
        const size = output_surface.surface.size() orelse return null;
        return .{ .width = size.width, .height = size.height };
    }

    /// The keyboard while shown, for the overlay set's key drain and
    /// repeat timer; null while hidden or when it could not be opened.
    pub fn keyboardInUse(self: *const Panel) ?*Keyboard {
        return self.keyboard;
    }

    /// Draws the surfaces that the compositor asked for or whose scene changed.
    pub fn update(self: *Panel, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        // Draws no icons; the parameter keeps the overlays' `update` alike.
        _ = icons;
        const session = self.session orelse return;
        var all_drawn = true;
        for (self.surfaces[0..self.surface_count], 0..) |*slot, output| {
            const output_surface = if (slot.*) |*found| found else continue;
            if (output_surface.surface.closed) {
                self.compositor_closed = true;
                return;
            }
            if (!self.dirty and !output_surface.surface.needs_draw) continue;
            if (!try self.drawOne(font, palette, output_surface, session, output)) all_drawn = false;
        }
        if (all_drawn) self.dirty = false;
    }

    // False when the surface cannot be drawn yet (no configure, or both
    // buffers still with the compositor).
    fn drawOne(self: *Panel, font: *Font, palette: *const theme.Palette, output_surface: *OutputSurface, session: *const Session, output: usize) !bool {
        const size = output_surface.surface.size() orelse return false;
        try self.prepareFrozen(output_surface, session.frozenPicture(output), .{ .width = size.width, .height = size.height }, palette);
        const buffer = try output_surface.buffers.acquire(size.width, size.height) orelse return false;
        try overlay_painter.draw(font, palette, buffer.canvas(), output_surface.frozen, output_surface.dimmed, session.sceneFor(output));
        try output_surface.surface.present(buffer);
        return true;
    }

    // Scales the frozen picture to the surface and dims a copy, once per
    // surface size (and again after a palette change).
    fn prepareFrozen(self: *Panel, output_surface: *OutputSurface, picture: Picture, size: area.Size, palette: *const theme.Palette) !void {
        if (std.meta.eql(output_surface.prepared_size, size)) return;
        output_surface.freeFrozen(self.allocator);
        const count = @as(usize, size.width) * size.height;
        const frozen = try self.allocator.alloc(u32, count);
        errdefer self.allocator.free(frozen);
        const dimmed = try self.allocator.alloc(u32, count);
        scaleNearest(picture, frozen, size);
        overlay_painter.dim(frozen, dimmed, palette);
        output_surface.frozen = frozen;
        output_surface.dimmed = dimmed;
        output_surface.prepared_size = size;
    }
};

/// Fills `out` (`size` pixels) with `picture` scaled by picking the nearest
/// pixel; a copy when the sizes match.
fn scaleNearest(picture: Picture, out: []u32, size: area.Size) void {
    for (0..size.height) |row| {
        const source_row = row * picture.height / size.height;
        for (0..size.width) |column| {
            const source_column = column * picture.width / size.width;
            out[row * size.width + column] = picture.pixels[source_row * picture.width + source_column];
        }
    }
}

test "nearest scaling copies equal sizes and halves a doubled picture" {
    var pixels = [_]u32{ 1, 2, 3, 4 };
    const picture = Picture{ .width = 2, .height = 2, .pixels = &pixels };
    var same: [4]u32 = undefined;
    scaleNearest(picture, &same, .{ .width = 2, .height = 2 });
    try std.testing.expectEqualSlices(u32, &pixels, &same);
    var small: [1]u32 = undefined;
    scaleNearest(picture, &small, .{ .width = 1, .height = 1 });
    try std.testing.expectEqual(@as(u32, 1), small[0]);
}

// Making surfaces needs a compositor; the headless check covers it.
test {
    std.testing.refAllDecls(Panel);
}
