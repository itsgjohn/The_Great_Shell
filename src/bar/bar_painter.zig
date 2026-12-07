// SPDX-License-Identifier: GPL-3.0-or-later
//! Measures and paints one bar: every area's modules in its pill, the title
//! fitted to the room the others leave. It also notes where the tags, the
//! tray and each popout trigger were drawn, for the pointer.

const std = @import("std");
const Canvas = @import("../draw/canvas.zig").Canvas;
const shapes = @import("../draw/shapes.zig");
const schema = @import("../config/schema.zig");
const Bar = @import("bar.zig").Bar;
const layout = @import("layout.zig");
const title_module = @import("modules/title.zig");
const PaintContext = @import("modules/paint_context.zig").PaintContext;
const controls_module = @import("modules/controls.zig");
const area_content = @import("area_content.zig");
const Item = area_content.Item;
const AreaContent = area_content.AreaContent;
const PopoutKind = @import("../popout/popout_kind.zig").Kind;

/// How far a lit module's highlight reaches past the module on each side.
const hover_pad = 4;
/// How far a lit module's highlight stays in from the pill's top and bottom.
const hover_inset = 3;

/// Paints the whole bar onto `canvas`.
/// `now_ms` fixes the animated parts (a sliding tag mark, hover highlights).
pub fn paint(bar: *Bar, canvas: Canvas, now_ms: i64) !void {
    var title_buffer: [title_module.buffer_capacity]u8 = undefined;
    var contents: [layout.area_count]AreaContent = undefined;
    const title_text = try measure(bar, canvas.width, &contents, &title_buffer);
    var width_slices: [layout.area_count][]const u32 = undefined;
    for (&width_slices, &contents) |*slice, *content| slice.* = content.widthSlice();
    const placements = layout.place(canvas.width, bar.height, width_slices);

    canvas.fill(bar.palette.surface);
    bar.tags_x = null;
    bar.tray_x = null;
    bar.controls_span = null;
    bar.popout_spans = .initFill(null);
    for (&contents, placements) |*content, placement| {
        try paintArea(bar, canvas, content, placement, title_text, now_ms);
    }
}

// Fills `contents` with every area's items and widths, and returns the
// title text to draw (which may live in `title_buffer`).
fn measure(
    bar: *Bar,
    bar_width: u32,
    contents: *[layout.area_count]AreaContent,
    title_buffer: *[title_module.buffer_capacity]u8,
) ![]const u8 {
    for (contents, &bar.areas, 0..) |*content, *area, index| {
        content.* = .{};
        if (index == @backingInt(layout.Area.left)) content.add(null, try iconWidth(bar));
        for (area.slice()) |module| try addModule(bar, content, module);
    }
    const room = titleRoom(bar_width, contents);
    const title_text = try title_module.fit(bar.font, bar.title.text.slice(), room, title_buffer);
    const title_width = if (title_text.len == 0) 0 else try bar.font.measure(title_text);
    for (contents) |*content| content.setWidthOf(@as(Item, .title), title_width);
    return title_text;
}

// The title's width is set later, once the room for it is known.
fn addModule(bar: *Bar, content: *AreaContent, module: schema.BarModule) !void {
    const context = paintContext(bar, 0);
    const width: u32 = switch (module) {
        .tags => bar.tags.width(&context),
        .title => 0,
        .clock => try bar.clock.width(&context),
        .tray => bar.tray.width(),
        .battery => try bar.battery.width(&context),
        .network => try bar.network.width(&context),
        .bluetooth => try bar.bluetooth.width(&context),
        .audio => try bar.audio.width(&context),
        .music => try bar.music.width(&context),
        .controls => try controls_module.width(&context),
    };
    content.add(module, width);
}

// In the center the title gets what the side pills and the center's other
// items leave; elsewhere it may use its full width.
fn titleRoom(bar_width: u32, contents: *const [layout.area_count]AreaContent) u32 {
    const center = &contents[@backingInt(layout.Area.center)];
    if (!center.holds(@as(Item, .title))) return title_module.title_max_width;
    const room = layout.centerRoom(
        bar_width,
        contents[@backingInt(layout.Area.left)].widthSlice(),
        contents[@backingInt(layout.Area.right)].widthSlice(),
    );
    const others = layout.contentWidth(center.widthSlice());
    if (others == 0) return room;
    return room -| (others + layout.module_gap);
}

fn paintArea(
    bar: *Bar,
    canvas: Canvas,
    content: *const AreaContent,
    placement: layout.AreaPlacement,
    title_text: []const u8,
    now_ms: i64,
) !void {
    const pill = placement.pill orelse return;
    // Half the height makes fully round ends.
    shapes.fillRoundedRect(canvas, pill, pill.height / 2, bar.palette.surface_container);
    for (content.items[0..content.len], content.widthSlice(), 0..) |item, width, index| {
        if (width == 0) continue;
        const x = placement.item_x[index];
        const popout = popoutOf(item);
        if (popout) |kind| paintHover(bar, canvas, pill, x, width, bar.hoverOf(kind, now_ms));
        try paintItem(bar, canvas, item, x, title_text, now_ms);
        if (popout) |kind| bar.popout_spans.set(kind, .{ .x = x, .width = width });
        if (item == @as(Item, .controls)) bar.controls_span = .{ .x = x, .width = width };
    }
}

// Lights the module behind its content: a pill a little wider than the
// module, in the colour of the pill mixed towards a brighter surface.
fn paintHover(bar: *const Bar, canvas: Canvas, pill: shapes.Rect, x: i32, width: u32, lit: f32) void {
    if (lit <= 0) return;
    const rect: shapes.Rect = .{
        .x = x - hover_pad,
        .y = pill.y + hover_inset,
        .width = width + 2 * hover_pad,
        .height = pill.height - 2 * hover_inset,
    };
    const colour = bar.palette.surface_container.mixFraction(bar.palette.surface_container_highest, lit);
    shapes.fillRoundedRect(canvas, rect, rect.height / 2, colour);
}

fn paintItem(bar: *Bar, canvas: Canvas, item: Item, x: i32, title_text: []const u8, now_ms: i64) !void {
    const module = item orelse return paintIcon(bar, canvas, x);
    const context = paintContext(bar, now_ms);
    switch (module) {
        .tags => {
            bar.tags.draw(&context, canvas, x);
            bar.tags_x = x;
        },
        .title => try bar.title.draw(&context, canvas, x, title_text),
        .clock => try bar.clock.draw(&context, canvas, x),
        .tray => {
            try bar.tray.draw(&context, canvas, x);
            bar.tray_x = x;
        },
        .battery => try bar.battery.draw(&context, canvas, x),
        .network => try bar.network.draw(&context, canvas, x),
        .bluetooth => try bar.bluetooth.draw(&context, canvas, x),
        .audio => try bar.audio.draw(&context, canvas, x),
        .music => try bar.music.draw(&context, canvas, x),
        .controls => try controls_module.draw(&context, canvas, x),
    }
}

// What the modules measure and draw with on this bar at `now_ms`.
fn paintContext(bar: *Bar, now_ms: i64) PaintContext {
    const metrics = bar.font.metrics();
    return .{
        .font = bar.font,
        .icons = bar.icons,
        .palette = &bar.palette,
        .height = bar.height,
        .baseline = layout.centredBaseline(bar.height, metrics.ascent, metrics.descent),
        .now_ms = now_ms,
    };
}

// Returns how wide the icon is, or 0 when the bar draws none.
fn iconWidth(bar: *Bar) !u32 {
    const icons = bar.icons orelse return 0;
    const name = bar.icon_name.slice();
    if (name.len == 0) return 0;
    return icons.width(name);
}

// Draws the icon with its left edge at `x`; only called when there is one.
fn paintIcon(bar: *Bar, canvas: Canvas, x: i32) !void {
    const icons = bar.icons.?;
    const metrics = icons.metrics();
    const baseline = layout.centredBaseline(bar.height, metrics.ascent, metrics.descent);
    try icons.draw(canvas, x, baseline, bar.icon_name.slice(), bar.palette.on_surface);
}

// The popout an item opens, if any.
fn popoutOf(item: Item) ?PopoutKind {
    const module = item orelse return null;
    return PopoutKind.forModule(module);
}

test "the battery item opens the battery popout" {
    try std.testing.expectEqual(@as(?PopoutKind, .battery), popoutOf(.battery));
    try std.testing.expectEqual(@as(?PopoutKind, null), popoutOf(null));
}

// A bar needs a compositor and fonts, so this only makes sure that the code
// compiles; the headless checks look at the pixels.
test {
    std.testing.refAllDecls(@This());
}
