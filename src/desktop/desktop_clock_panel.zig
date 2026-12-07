// SPDX-License-Identifier: GPL-3.0-or-later
//! The desktop clock on screen: one layer surface per chosen output on the
//! `bottom` layer (under windows, above the wallpaper), click-through, with
//! no keyboard and no exclusive zone. Nothing exists while the clock is
//! off. The surfaces are redrawn when the minute (or second) changes, when
//! the palette changes and when the config changes.

const std = @import("std");
const Screen = @import("../overlays/overlay_screen.zig").Screen;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const Connection = @import("../wayland/connection.zig").Connection;
const layer_surface = @import("../wayland/layer_surface.zig");
const LayerSurface = layer_surface.LayerSurface;
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const Canvas = @import("../draw/canvas.zig").Canvas;
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const FontLibrary = @import("../text/font_face.zig").FontLibrary;
const font_defaults = @import("../text/defaults.zig");
const local_time = @import("../clock/local_time.zig");
const face_painter = @import("face_painter.zig");
const placement = @import("clock_placement.zig");
const translucent = @import("translucent.zig");

/// Compositor rules can match the surfaces by this name.
const namespace = "ryoku-desktop-clock";

const Size = face_painter.Size;

/// One output's surface.
const OpenSurface = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
    /// The size last asked for.
    wanted: Size,
};

/// The two fonts and the sizes they were opened at.
const OpenFonts = struct {
    main: *Font,
    date: *Font,
    main_size: u32,
    date_size: u32,

    fn close(self: OpenFonts) void {
        self.date.close();
        self.main.close();
    }
};

/// The time and date to show, read once per frame.
const Moment = struct {
    parts: local_time.Parts,
    date_buffer: [local_time.date_buffer_capacity]u8 = undefined,
    date_len: usize = 0,

    fn read() local_time.Error!Moment {
        var moment = Moment{ .parts = try local_time.partsNow() };
        moment.date_len = (try local_time.formatDateNow(&moment.date_buffer)).len;
        return moment;
    }

    fn dateText(self: *const Moment) []const u8 {
        return self.date_buffer[0..self.date_len];
    }
};

/// What `translucent.render` calls to draw one frame.
const ScenePainter = struct {
    scene: face_painter.Scene,

    pub fn paint(self: ScenePainter, canvas: Canvas) !void {
        try face_painter.paint(canvas, self.scene);
    }
};

/// The desktop clock's surfaces. Make with `.{}`; free with `deinit` before
/// the connection and the font library go.
pub const Panel = struct {
    /// Draws no icons from the overlay set's own icon font.
    pub const uses_own_icon_font = false;
    /// Never takes the keyboard.
    pub const takes_keyboard = false;

    allocator: std.mem.Allocator = undefined,
    /// The settings now in force; null while the clock is off.
    settings: ?schema.DesktopClock = null,
    surfaces: std.ArrayList(OpenSurface) = .empty,
    fonts: ?OpenFonts = null,
    /// Set when what is shown changed; cleared after the next draw.
    dirty: bool = false,

    /// Removes every surface and closes the fonts.
    pub fn deinit(self: *Panel) void {
        self.closeSurfaces();
        self.surfaces.deinit(self.allocator);
        self.closeFonts();
    }

    /// Animation frames drawn so far, for the exit log: none, as it does
    /// not animate.
    pub fn frameCount(_: *const Panel) u64 {
        return 0;
    }

    /// Repaints on the next `update`, for a new palette.
    pub fn markDirty(self: *Panel) void {
        self.dirty = true;
    }

    /// Follows `wanted`: null (or disabled) removes everything; new
    /// placement remakes the surfaces; anything else just redraws. Call it
    /// on every tick too, as it marks the clock for a redraw. Failures are
    /// logged; the clock then stays off until the next call.
    pub fn show(self: *Panel, screen: Screen, wanted: ?schema.DesktopClock) void {
        self.allocator = screen.allocator;
        const settings = wanted orelse return self.hide();
        if (!settings.enabled) return self.hide();
        const previous = self.settings;
        self.settings = settings;
        const placed_before = if (previous) |before| samePlacement(before, settings) else false;
        if (!placed_before) self.closeSurfaces();
        self.openFonts(screen.library, settings) catch |err| {
            std.log.warn("desktop_clock: cannot open a font: {s}", .{@errorName(err)});
            return;
        };
        self.dirty = true;
        const face_changed = if (previous) |before| before.face != settings.face else true;
        if (self.surfaces.items.len == 0) self.openSurfaces(screen.connection, settings);
        if (!placed_before or face_changed) logShown(settings.face, self.surfaces.items.len);
    }

    /// True when `surface` is one of the desktop clock's.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        for (self.surfaces.items) |open| {
            if (open.surface.id() == surface) return true;
        }
        return false;
    }

    /// Draws the surfaces that need it with `palette`'s colours.
    pub fn update(self: *Panel, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        // The clock has fonts of its own and no icons; the parameters keep
        // the overlays' `update` alike.
        _ = font;
        _ = icons;
        const settings = self.settings orelse return;
        const fonts = self.fonts orelse return;
        const now = Moment.read() catch |err| {
            std.log.warn("desktop_clock: cannot read the time: {s}", .{@errorName(err)});
            return;
        };
        var index: usize = 0;
        while (index < self.surfaces.items.len) {
            const open = &self.surfaces.items[index];
            if (open.surface.closed) {
                self.removeSurface(index);
                continue;
            }
            try self.updateSurface(open, sceneFor(settings, fonts, palette, &now));
            index += 1;
        }
        self.dirty = false;
    }

    fn hide(self: *Panel) void {
        self.settings = null;
        self.closeSurfaces();
        self.closeFonts();
    }

    fn updateSurface(self: *Panel, open: *OpenSurface, scene: face_painter.Scene) !void {
        const wanted = try face_painter.contentSize(scene);
        if (!std.meta.eql(wanted, open.wanted)) {
            open.wanted = wanted;
            open.surface.requestSize(wanted.width, wanted.height);
        }
        if (!open.surface.needs_draw and !self.dirty) return;
        const size = open.surface.size() orelse return;
        if (size.width == 0 or size.height == 0) return;
        const buffer = try open.buffers.acquire(size.width, size.height) orelse return;
        try translucent.render(self.allocator, buffer.canvas(), ScenePainter{ .scene = scene });
        try open.surface.present(buffer);
    }

    // Makes a surface on each output the settings choose. One that cannot
    // be made is logged and skipped.
    fn openSurfaces(self: *Panel, connection: *const Connection, settings: schema.DesktopClock) void {
        const fonts = self.fonts orelse return;
        const moment = Moment.read() catch return;
        const size = face_painter.contentSize(sceneFor(settings, fonts, &theme.Palette{}, &moment)) catch |err| {
            std.log.warn("desktop_clock: cannot measure the clock: {s}", .{@errorName(err)});
            return;
        };
        for (0..connection.outputCount()) |output_index| {
            if (!settings.outputs.includes(connection.outputName(output_index) orelse "")) continue;
            self.openSurface(connection, output_index, settings, size) catch |err| {
                std.log.warn("desktop_clock: cannot open a surface: {s}", .{@errorName(err)});
            };
        }
    }

    fn openSurface(self: *Panel, connection: *const Connection, output_index: usize, settings: schema.DesktopClock, size: Size) !void {
        try self.surfaces.ensureUnusedCapacity(self.allocator, 1);
        const surface = try LayerSurface.create(self.allocator, connection, output_index, .{
            .namespace = namespace,
            .width = size.width,
            .height = size.height,
            .exclusive_zone = 0,
            .anchors = placement.anchorsFor(settings.position),
            .margins = placement.marginsFor(settings.margin),
            .layer = .bottom,
            .click_through = true,
        });
        self.surfaces.appendAssumeCapacity(.{
            .surface = surface,
            .buffers = BufferPair.init(self.allocator, connection, .translucent),
            .wanted = size,
        });
    }

    fn removeSurface(self: *Panel, index: usize) void {
        var open = self.surfaces.swapRemove(index);
        // The surface goes first, so the buffers are no longer shown when freed.
        open.surface.destroy();
        open.buffers.deinit();
    }

    fn closeSurfaces(self: *Panel) void {
        while (self.surfaces.items.len > 0) self.removeSurface(self.surfaces.items.len - 1);
    }

    // Opens the fonts for `settings`, replacing ones of other sizes.
    fn openFonts(self: *Panel, library: FontLibrary, settings: schema.DesktopClock) !void {
        const date_size = face_painter.dateFontSize(settings.face, settings.size);
        if (self.fonts) |open| {
            if (open.main_size == settings.size and open.date_size == date_size) return;
        }
        self.closeFonts();
        const main = try Font.open(self.allocator, library, font_defaults.ui_font_family, settings.size);
        errdefer main.close();
        const date = try Font.open(self.allocator, library, font_defaults.ui_font_family, date_size);
        self.fonts = .{ .main = main, .date = date, .main_size = settings.size, .date_size = date_size };
    }

    fn closeFonts(self: *Panel) void {
        if (self.fonts) |open| open.close();
        self.fonts = null;
    }
};

fn logShown(face: schema.ClockFace, output_count: usize) void {
    std.log.info("desktop_clock: {s} on {d} output(s)", .{ @tagName(face), output_count });
}

// The scene for `settings` at `moment`, coloured from `palette`.
fn sceneFor(settings: schema.DesktopClock, fonts: OpenFonts, palette: *const theme.Palette, moment: *const Moment) face_painter.Scene {
    return .{
        .face = settings.face,
        .size = settings.size,
        .show_date = settings.date,
        .format_12h = settings.format_12h,
        .seconds_hand = settings.seconds,
        .parts = moment.parts,
        .date_text = moment.dateText(),
        .ink = palette.colourOf(settings.color.slice()) orelse palette.on_surface,
        .disc = palette.surface_container,
        .tick = palette.outline,
        .accent = palette.primary,
        .fonts = .{ .main = fonts.main, .date = fonts.date },
    };
}

/// True when two settings put the surfaces in the same places: the same
/// outputs, position and margin. Other differences need only a redraw.
fn samePlacement(first: schema.DesktopClock, second: schema.DesktopClock) bool {
    if (first.position != second.position or first.margin != second.margin) return false;
    if (first.outputs.len != second.outputs.len) return false;
    for (first.outputs.items[0..first.outputs.len], second.outputs.items[0..second.outputs.len]) |*one, *other| {
        if (!std.mem.eql(u8, one.slice(), other.slice())) return false;
    }
    return true;
}

test "a face, size or colour change keeps the surfaces, a new place does not" {
    const base = schema.DesktopClock{};
    var other = base;
    other.face = .analog;
    other.size = 120;
    other.color = try schema.Name.of("primary");
    try std.testing.expect(samePlacement(base, other));
    other.position = .top_left;
    try std.testing.expect(!samePlacement(base, other));
    other = base;
    other.margin = 10;
    try std.testing.expect(!samePlacement(base, other));
    other = base;
    try other.outputs.append(try schema.Name.of("DP-1"));
    try std.testing.expect(!samePlacement(base, other));
}

test "a new panel holds nothing" {
    var panel = Panel{ .allocator = std.testing.allocator };
    defer panel.deinit();
    try std.testing.expect(panel.settings == null);
    try std.testing.expectEqual(@as(usize, 0), panel.surfaces.items.len);
    // A panel with nothing shown never reaches the font.
    try panel.update(undefined, null, &theme.Palette{});
}
