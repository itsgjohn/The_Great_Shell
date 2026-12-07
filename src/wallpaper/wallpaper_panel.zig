// SPDX-License-Identifier: GPL-3.0-or-later
//! The wallpaper on screen: one layer surface per output on the `background`
//! layer, click-through, with no keyboard and no exclusive zone of its own
//! (-1 so that bars do not push it around). Nothing exists while the
//! wallpaper is off. A picture is decoded only when a surface needs it
//! painted, scaled once into the output-sized buffer, and then freed; a
//! picture that cannot be read leaves what the surface already shows.

const std = @import("std");
const Screen = @import("../overlays/overlay_screen.zig").Screen;
const SurfaceId = @import("../wayland/pointer.zig").SurfaceId;
const schema = @import("../config/schema.zig");
const theme = @import("../theme.zig");
const Font = @import("../text/font.zig").Font;
const IconSet = @import("../draw/icon_set.zig").IconSet;
const Connection = @import("../wayland/connection.zig").Connection;
const LayerSurface = @import("../wayland/layer_surface.zig").LayerSurface;
const BufferPair = @import("../wayland/buffer_pair.zig").BufferPair;
const decode = @import("../image/decode.zig");
const wallpaper_painter = @import("wallpaper_painter.zig");
const wallpaper_state = @import("wallpaper_state.zig");
const Crossfade = @import("crossfade.zig").Crossfade;
const Animator = @import("../anim/animator.zig").Animator;
const ShmBuffer = @import("../wayland/shm_buffer.zig").ShmBuffer;
const durations = @import("../anim/durations.zig");
const easing = @import("../anim/easing.zig");
const monotonic = @import("../anim/monotonic.zig");
const Canvas = @import("../draw/canvas.zig").Canvas;

/// Compositor rules can match the surfaces by this name.
const namespace = "ryoku-wallpaper";
/// Tells the compositor to ignore other surfaces' exclusive zones.
const ignore_exclusive_zones = -1;

/// What the wallpaper should show: the config's picture and fill, and what
/// `wallpaper set` chose.
pub const Wanted = struct {
    fill: schema.WallpaperFill,
    config_path: schema.Path,
    chosen: wallpaper_state.Table,

    /// The picture for `output`: the chosen one, else the config's, else
    /// empty (the `surface` colour only).
    pub fn pathFor(self: *const Wanted, output: []const u8) []const u8 {
        if (self.chosen.pathFor(output)) |path| return path;
        return self.config_path.slice();
    }
};

/// What a surface was last painted with.
const Shown = struct {
    path: schema.Path,
    fill: schema.WallpaperFill,
    width: u32,
    height: u32,
    background: u32,
};

/// One output's surface.
const OpenSurface = struct {
    surface: *LayerSurface,
    buffers: BufferPair,
    output: schema.Name,
    shown: ?Shown = null,
    /// A path that could not be read; not tried again until another is asked for.
    failed: schema.Path = .{},
    /// The buffer shown last, whose pixels a crossfade starts from. Only
    /// used while its size is the surface's.
    last_presented: ?*ShmBuffer = null,
    /// The fade to a new picture, while one runs.
    fade: ?Crossfade = null,
};

/// A decoded picture kept while the surfaces are painted.
const Cached = struct {
    path: schema.Path,
    image: decode.Image,
};

/// The wallpaper's surfaces. Make with `.{}`; free with `deinit` before the
/// connection goes.
pub const Panel = struct {
    /// Draws no icons from the overlay set's own icon font.
    pub const uses_own_icon_font = false;
    /// Never takes the keyboard.
    pub const takes_keyboard = false;

    allocator: std.mem.Allocator = undefined,
    io: std.Io = undefined,
    /// The settings now in force; null while the wallpaper is off.
    wanted: ?Wanted = null,
    surfaces: std.ArrayList(OpenSurface) = .empty,
    cache: ?Cached = null,
    /// Times the crossfades; off when `[animation] enabled` is false.
    animator: Animator = .{ .settings = .{}, .surface_name = "wallpaper" },

    /// Removes every surface and frees what is held.
    pub fn deinit(self: *Panel) void {
        self.closeSurfaces();
        self.surfaces.deinit(self.allocator);
        self.dropCache();
    }

    /// Follows `wanted`: null removes everything; otherwise makes a surface
    /// for each output that lacks one and paints on the next `update`.
    pub fn show(self: *Panel, screen: Screen, wanted: ?Wanted) void {
        self.allocator = screen.allocator;
        self.io = screen.io;
        self.animator.settings = screen.animation;
        self.wanted = wanted orelse return self.hide();
        for (0..screen.connection.outputCount()) |output_index| {
            const name = screen.connection.outputName(output_index) orelse "";
            if (self.hasSurfaceFor(name)) continue;
            self.openSurface(screen.connection, output_index, name) catch |err| {
                std.log.warn("wallpaper: cannot open a surface on {s}: {s}", .{ name, @errorName(err) });
            };
        }
    }

    /// True when `surface` is one of the wallpaper's.
    pub fn isSurface(self: *const Panel, surface: SurfaceId) bool {
        for (self.surfaces.items) |open| {
            if (open.surface.id() == surface) return true;
        }
        return false;
    }

    /// Keeps `image`, the decoded file at `path`, for the next `update`, so
    /// a picture that `wallpaper set` already decoded is not decoded again.
    /// The panel owns the pixels from here.
    pub fn stage(self: *Panel, path: []const u8, image: decode.Image) void {
        self.dropCache();
        const kept_path = schema.Path.of(path) catch {
            var unused = image;
            unused.deinit(self.allocator);
            return;
        };
        self.cache = .{ .path = kept_path, .image = image };
    }

    /// True when some output is named `name`.
    pub fn hasOutput(self: *const Panel, name: []const u8) bool {
        return self.hasSurfaceFor(name);
    }

    /// Nothing to do: `update` compares the fill with the palette's on
    /// every call, so a new palette repaints by itself.
    pub fn markDirty(_: *Panel) void {}

    /// Crossfade frames drawn so far, for the exit log.
    pub fn frameCount(self: *const Panel) u64 {
        return self.animator.frames;
    }

    /// Paints the surfaces whose picture, fill, size or background changed.
    pub fn update(self: *Panel, font: *Font, icons: ?IconSet, palette: *const theme.Palette) !void {
        // Draws no text or icons; the parameters keep the overlays' `update` alike.
        _ = font;
        _ = icons;
        const wanted = self.wanted orelse return;
        defer self.dropCache();
        var index: usize = 0;
        while (index < self.surfaces.items.len) {
            const open = &self.surfaces.items[index];
            if (open.surface.closed) {
                self.removeSurface(index);
                continue;
            }
            try self.updateSurface(open, &wanted, palette.surface);
            index += 1;
        }
    }

    fn hide(self: *Panel) void {
        self.wanted = null;
        self.closeSurfaces();
        self.dropCache();
    }

    fn hasSurfaceFor(self: *const Panel, name: []const u8) bool {
        for (self.surfaces.items) |*open| {
            if (std.mem.eql(u8, open.output.slice(), name)) return true;
        }
        return false;
    }

    fn updateSurface(self: *Panel, open: *OpenSurface, wanted: *const Wanted, background: theme.Rgb) !void {
        const size = open.surface.size() orelse return;
        if (size.width == 0 or size.height == 0) return;
        self.forgetStaleBuffer(open, size.width, size.height);
        const path = wanted.pathFor(open.output.slice());
        const asked = Shown{
            .path = schema.Path.of(path) catch .{},
            .fill = wanted.fill,
            .width = size.width,
            .height = size.height,
            .background = background.toXrgb(),
        };
        if (open.failed.len != 0 and !std.mem.eql(u8, open.failed.slice(), path)) open.failed = .{};
        const unchanged = !open.surface.needs_draw and open.shown != null and std.meta.eql(open.shown.?, asked);
        if (unchanged) return self.continueFade(open);

        const fades = if (open.shown) |shown| fadesBetween(shown, asked) else false;
        const picture = self.pictureFor(open, path);
        // A file that cannot be read keeps what is shown; no path means solid.
        if (picture == null and path.len != 0 and open.shown != null) return;
        const before = if (fades and self.animator.settings.enabled) self.snapshotShown(open) else null;
        const buffer = try open.buffers.acquire(size.width, size.height) orelse {
            if (before) |pixels| self.allocator.free(pixels);
            return;
        };

        if (before) |pixels| {
            try self.startFade(open, buffer, pixels, picture, background, wanted.fill);
        } else {
            self.dropFade(open);
            try paintPicture(self.allocator, buffer.canvas(), picture, background, wanted.fill);
            try open.surface.present(buffer);
            open.last_presented = buffer;
        }
        var painted = asked;
        if (picture == null) painted.path = .{};
        open.shown = painted;
        logPainted(open, painted);
    }

    // A fade needs the same size and a different picture or fill; a repaint
    // that only redraws the same thing is shown at once.
    fn fadesBetween(shown: Shown, asked: Shown) bool {
        if (shown.width != asked.width or shown.height != asked.height) return false;
        return !std.mem.eql(u8, shown.path.slice(), asked.path.slice()) or shown.fill != asked.fill;
    }

    // A copy of what the surface shows now, or null when that is unknown.
    fn snapshotShown(self: *Panel, open: *OpenSurface) ?[]u32 {
        const shown = open.last_presented orelse return null;
        return self.allocator.dupe(u32, shown.canvas().pixels) catch null;
    }

    // The buffer shown last is useless once the surface changes size: the
    // pair frees buffers of the old size on the next `acquire`.
    fn forgetStaleBuffer(self: *Panel, open: *OpenSurface, width: u32, height: u32) void {
        const last = open.last_presented orelse return;
        if (last.width == width and last.height == height) return;
        open.last_presented = null;
        self.dropFade(open);
    }

    // Paints the new picture into its own array and fades from `before`
    // (which this takes over) to it.
    fn startFade(self: *Panel, open: *OpenSurface, buffer: *ShmBuffer, before: []u32, picture: ?*const decode.Image, background: theme.Rgb, fill: schema.WallpaperFill) !void {
        errdefer self.allocator.free(before);
        const after = try self.allocator.alloc(u32, before.len);
        errdefer self.allocator.free(after);
        const target = Canvas{ .pixels = after, .width = buffer.width, .height = buffer.height };
        try paintPicture(self.allocator, target, picture, background, fill);
        self.dropFade(open);
        const now = monotonic.nowMs();
        const tween = self.animator.start("wallpaper fade", 0, 1, durations.wallpaper_fade_ms, easing.standard, now) orelse {
            std.mem.copyForwards(u32, buffer.canvas().pixels, after);
            self.allocator.free(before);
            self.allocator.free(after);
            try open.surface.present(buffer);
            open.last_presented = buffer;
            return;
        };
        open.fade = .{ .from = before, .to = after, .tween = tween };
        try self.presentFade(open, buffer, now);
    }

    // Draws the next frame of a running fade when the compositor asks.
    fn continueFade(self: *Panel, open: *OpenSurface) !void {
        if (open.fade == null) return;
        if (!open.surface.frameReady()) return;
        const size = open.surface.size() orelse return;
        const buffer = try open.buffers.acquire(size.width, size.height) orelse return;
        try self.presentFade(open, buffer, monotonic.nowMs());
    }

    fn presentFade(self: *Panel, open: *OpenSurface, buffer: *ShmBuffer, now: i64) !void {
        const fade = &open.fade.?;
        fade.blendInto(buffer.canvas(), now);
        const moving = !fade.done(now);
        if (self.animator.frameDrawn(moving, now)) try open.surface.requestFrame();
        try open.surface.present(buffer);
        open.last_presented = buffer;
        if (!moving) self.dropFade(open);
    }

    fn dropFade(self: *Panel, open: *OpenSurface) void {
        var fade = open.fade orelse return;
        fade.deinit(self.allocator);
        open.fade = null;
    }

    // The decoded picture at `path`, or null when there is none to draw: no
    // path, or a file that cannot be read (logged once per path).
    fn pictureFor(self: *Panel, open: *OpenSurface, path: []const u8) ?*const decode.Image {
        if (path.len == 0) return null;
        if (std.mem.eql(u8, open.failed.slice(), path)) return null;
        if (self.cache) |*kept| {
            if (std.mem.eql(u8, kept.path.slice(), path)) return &kept.image;
        }
        const image = decode.decodeFile(self.io, self.allocator, path) catch |err| {
            std.log.warn("wallpaper: cannot load {s} ({s})", .{ path, @errorName(err) });
            open.failed = schema.Path.of(path) catch .{};
            return null;
        };
        self.dropCache();
        self.cache = .{ .path = schema.Path.of(path) catch .{}, .image = image };
        return &self.cache.?.image;
    }

    fn openSurface(self: *Panel, connection: *const Connection, output_index: usize, name: []const u8) !void {
        try self.surfaces.ensureUnusedCapacity(self.allocator, 1);
        const output = try schema.Name.of(name);
        const surface = try LayerSurface.create(self.allocator, connection, output_index, .{
            .namespace = namespace,
            .height = 0,
            .exclusive_zone = ignore_exclusive_zones,
            .anchors = .{ .top = true, .bottom = true, .left = true, .right = true },
            .layer = .background,
            .click_through = true,
        });
        self.surfaces.appendAssumeCapacity(.{
            .surface = surface,
            .buffers = BufferPair.init(self.allocator, connection, .solid),
            .output = output,
        });
    }

    fn removeSurface(self: *Panel, index: usize) void {
        var open = self.surfaces.swapRemove(index);
        self.dropFade(&open);
        // The surface goes first, so the buffers are no longer shown when freed.
        open.surface.destroy();
        open.buffers.deinit();
    }

    fn closeSurfaces(self: *Panel) void {
        while (self.surfaces.items.len > 0) self.removeSurface(self.surfaces.items.len - 1);
    }

    fn dropCache(self: *Panel) void {
        var kept = self.cache orelse return;
        kept.image.deinit(self.allocator);
        self.cache = null;
    }
};

// Fills `canvas` with the picture in the fill mode, or with the background
// colour when there is none.
fn paintPicture(allocator: std.mem.Allocator, canvas: Canvas, picture: ?*const decode.Image, background: theme.Rgb, fill: schema.WallpaperFill) !void {
    if (picture) |image| return wallpaper_painter.paint(allocator, canvas, background, image, fill);
    canvas.fill(background);
}

fn logPainted(open: *const OpenSurface, shown: Shown) void {
    if (shown.path.len == 0) {
        std.log.info("wallpaper: solid on {s} ({d}x{d})", .{ open.output.slice(), shown.width, shown.height });
        return;
    }
    std.log.info("wallpaper: {s} on {s} ({d}x{d}, {s})", .{ shown.path.slice(), open.output.slice(), shown.width, shown.height, @tagName(shown.fill) });
}

test "a chosen picture beats the config's, which beats none" {
    var wanted = Wanted{ .fill = .cover, .config_path = try schema.Path.of("/config.png"), .chosen = .{} };
    try std.testing.expectEqualStrings("/config.png", wanted.pathFor("DP-1"));
    try wanted.chosen.setOutput("DP-1", "/chosen.png");
    try std.testing.expectEqualStrings("/chosen.png", wanted.pathFor("DP-1"));
    try std.testing.expectEqualStrings("/config.png", wanted.pathFor("DP-2"));
    wanted.config_path = .{};
    try std.testing.expectEqualStrings("", wanted.pathFor("DP-2"));
}

test "a new panel holds nothing" {
    var panel = Panel{ .allocator = std.testing.allocator };
    defer panel.deinit();
    try std.testing.expect(panel.wanted == null);
    try std.testing.expectEqual(@as(usize, 0), panel.surfaces.items.len);
    // A panel with nothing shown never reaches the font.
    try panel.update(undefined, null, &theme.Palette{});
}

test "only a new picture or fill at the same size fades" {
    const shown = Shown{ .path = try schema.Path.of("/a.png"), .fill = .cover, .width = 10, .height = 10, .background = 0 };
    var asked = shown;
    try std.testing.expect(!Panel.fadesBetween(shown, asked));
    asked.path = try schema.Path.of("/b.png");
    try std.testing.expect(Panel.fadesBetween(shown, asked));
    asked = shown;
    asked.fill = .tile;
    try std.testing.expect(Panel.fadesBetween(shown, asked));
    asked = shown;
    asked.width = 20;
    try std.testing.expect(!Panel.fadesBetween(shown, asked));
}
