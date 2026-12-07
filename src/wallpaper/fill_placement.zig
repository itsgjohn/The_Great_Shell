// SPDX-License-Identifier: GPL-3.0-or-later
//! The maths of the wallpaper fill modes: where a picture goes on an output
//! and at what size. Pure numbers, no pixels, so every mode is tested here.

const std = @import("std");
const schema = @import("../config/schema.zig");

/// Where to draw a picture. For a tiled picture the rectangle is the first
/// tile and the picture repeats from it.
pub const Placement = struct {
    /// Position of the top left corner; negative when the picture overhangs.
    x: i32,
    y: i32,
    /// The size to draw the picture at.
    width: u32,
    height: u32,
    /// True when the picture repeats across the whole output.
    tiled: bool = false,
};

/// Works out where a `picture_width` x `picture_height` picture goes on an
/// `output_width` x `output_height` output in `mode`. All sizes must be at
/// least 1.
pub fn place(mode: schema.WallpaperFill, picture_width: u32, picture_height: u32, output_width: u32, output_height: u32) Placement {
    return switch (mode) {
        .stretch => .{ .x = 0, .y = 0, .width = output_width, .height = output_height },
        .center => centred(picture_width, picture_height, output_width, output_height),
        .tile => .{ .x = 0, .y = 0, .width = picture_width, .height = picture_height, .tiled = true },
        .cover => scaledToFit(picture_width, picture_height, output_width, output_height, true),
        .contain => scaledToFit(picture_width, picture_height, output_width, output_height, false),
    };
}

// A rectangle of the given size in the middle of the output; odd leftovers
// go to the right and bottom.
fn centred(width: u32, height: u32, output_width: u32, output_height: u32) Placement {
    return .{
        .x = @divTrunc(@as(i32, @intCast(output_width)) - @as(i32, @intCast(width)), 2),
        .y = @divTrunc(@as(i32, @intCast(output_height)) - @as(i32, @intCast(height)), 2),
        .width = width,
        .height = height,
    };
}

// Scales the picture, keeping its shape, until it just covers the output
// (`cover`) or just fits inside it (`contain`), then centres it.
fn scaledToFit(width: u32, height: u32, output_width: u32, output_height: u32, cover: bool) Placement {
    // Compared as cross products so no division rounds the answer.
    const picture_is_wider = @as(u64, width) * output_height > @as(u64, height) * output_width;
    const match_height = picture_is_wider == cover;
    const scaled_width = if (match_height) divideRoundUp(width, output_height, height) else output_width;
    const scaled_height = if (match_height) output_height else divideRoundUp(height, output_width, width);
    return centred(scaled_width, scaled_height, output_width, output_height);
}

// ceil(value * numerator / denominator), at least 1.
fn divideRoundUp(value: u32, numerator: u32, denominator: u32) u32 {
    const product = @as(u64, value) * numerator;
    const quotient = (product + denominator - 1) / denominator;
    return @intCast(@max(quotient, 1));
}

fn expectPlacement(expected: Placement, actual: Placement) !void {
    try std.testing.expectEqual(expected, actual);
}

test "stretch fills the output whatever the picture's shape" {
    try expectPlacement(.{ .x = 0, .y = 0, .width = 1280, .height = 720 }, place(.stretch, 64, 32, 1280, 720));
}

test "cover scales until both sides are filled and cuts the overflow" {
    // A wide picture on a square output matches the height and overhangs sideways.
    try expectPlacement(.{ .x = -50, .y = 0, .width = 200, .height = 100 }, place(.cover, 2, 1, 100, 100));
    // A tall picture matches the width and overhangs downwards.
    try expectPlacement(.{ .x = 0, .y = -50, .width = 100, .height = 200 }, place(.cover, 1, 2, 100, 100));
    // The same shape needs no cutting.
    try expectPlacement(.{ .x = 0, .y = 0, .width = 1280, .height = 720 }, place(.cover, 64, 36, 1280, 720));
}

test "contain scales until the picture fits and leaves bars" {
    try expectPlacement(.{ .x = 0, .y = 25, .width = 100, .height = 50 }, place(.contain, 2, 1, 100, 100));
    try expectPlacement(.{ .x = 25, .y = 0, .width = 50, .height = 100 }, place(.contain, 1, 2, 100, 100));
}

test "center keeps the picture's size and may cut it" {
    try expectPlacement(.{ .x = 3, .y = 1, .width = 2, .height = 1 }, place(.center, 2, 1, 8, 3));
    try expectPlacement(.{ .x = -4, .y = -2, .width = 10, .height = 6 }, place(.center, 10, 6, 2, 2));
}

test "tile starts at the corner at the picture's size" {
    try expectPlacement(.{ .x = 0, .y = 0, .width = 2, .height = 1, .tiled = true }, place(.tile, 2, 1, 8, 3));
}

test "a thin picture never scales to zero" {
    const thin = place(.contain, 1000, 1, 10, 10);
    try std.testing.expect(thin.width >= 1 and thin.height >= 1);
}
