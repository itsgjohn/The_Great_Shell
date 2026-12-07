// SPDX-License-Identifier: GPL-3.0-or-later
//! The colours the shell draws with: the `Rgb` type and the palette of
//! Material colour roles that every surface takes its colours from.

const std = @import("std");

/// Length of the text `#rrggbb`.
const hex_length = 7;
/// The amount at which `mix` returns the other colour completely.
pub const full_amount = 255;

/// An opaque colour with 8 bits per channel.
pub const Rgb = struct {
    red: u8,
    green: u8,
    blue: u8,

    /// Returns the colour as an XRGB8888 pixel, `0x00RRGGBB`.
    pub fn toXrgb(self: Rgb) u32 {
        return @as(u32, self.red) << 16 | @as(u32, self.green) << 8 | self.blue;
    }

    /// Returns the colour of an XRGB8888 pixel; the unused top byte is dropped.
    pub fn fromXrgb(pixel: u32) Rgb {
        return .{
            .red = @truncate(pixel >> 16),
            .green = @truncate(pixel >> 8),
            .blue = @truncate(pixel),
        };
    }

    /// Returns this colour moved towards `other` by `amount` out of 255: 0
    /// keeps it, 255 gives `other`. Used for anti-aliased edges and for the
    /// see-through tints of the reference design, which a shm buffer without
    /// alpha can only show pre-mixed.
    pub fn mix(self: Rgb, other: Rgb, amount: u8) Rgb {
        return .{
            .red = mixChannel(self.red, other.red, amount),
            .green = mixChannel(self.green, other.green, amount),
            .blue = mixChannel(self.blue, other.blue, amount),
        };
    }

    /// Like `mix`, with the amount as a fraction from 0 to 1 (clamped), for
    /// animated values.
    pub fn mixFraction(self: Rgb, other: Rgb, fraction: f32) Rgb {
        const clamped = std.math.clamp(fraction, 0, 1);
        return self.mix(other, @intFromFloat(@round(clamped * full_amount)));
    }

    /// Reads `#rrggbb` (hex digits in either case). Returns null for any other text.
    pub fn parseHex(text: []const u8) ?Rgb {
        if (text.len != hex_length or text[0] != '#') return null;
        // parseInt would also accept a leading '+', so check the digits ourselves.
        for (text[1..]) |character| {
            if (!std.ascii.isHex(character)) return null;
        }
        const red = std.fmt.parseInt(u8, text[1..3], 16) catch return null;
        const green = std.fmt.parseInt(u8, text[3..5], 16) catch return null;
        const blue = std.fmt.parseInt(u8, text[5..7], 16) catch return null;
        return .{ .red = red, .green = green, .blue = blue };
    }
};

// Moves one channel from `old` towards `new`. Signed, because `new` may be
// darker than `old`.
fn mixChannel(old: u8, new: u8, amount: u8) u8 {
    const difference = @as(i32, new) - old;
    return @intCast(old + @divTrunc(difference * amount, full_amount));
}

/// Builds a colour from `0xRRGGBB`, so the defaults below read like the
/// reference's hex strings.
fn hex(value: u24) Rgb {
    return Rgb.fromXrgb(value);
}

/// How many colour roles the palette has.
pub const role_count = @typeInfo(Palette).@"struct".field_names.len;

/// A set of roles, by `Palette.roleIndex`.
pub const RoleSet = std.bit_set.StaticBitSet(role_count);

/// The Material 3 colour roles, named as in the reference (`onSurface` becomes
/// `on_surface`). The same names are the keys of `[theme]` in `shell.conf`.
/// Defaults are the reference shell's compiled fallbacks: the desktop scheme
/// (cool near-black with the Ryoku red) where it names a role, else the
/// shell's `Theme.qml`.
pub const Palette = struct {
    surface: Rgb = hex(0x17161d),
    surface_variant: Rgb = hex(0x1a1d1f),
    surface_container_lowest: Rgb = hex(0x0f0c07),
    surface_container_low: Rgb = hex(0x1a1d1f),
    surface_container: Rgb = hex(0x26242d),
    surface_container_high: Rgb = hex(0x3d4144),
    surface_container_highest: Rgb = hex(0x4b4e55),
    on_surface: Rgb = hex(0xf5f3ff),
    on_surface_variant: Rgb = hex(0x9aa3c8),
    inverse_surface: Rgb = hex(0xcacccc),
    inverse_on_surface: Rgb = hex(0x101315),
    primary: Rgb = hex(0xe2342a),
    on_primary: Rgb = hex(0x101315),
    primary_container: Rgb = hex(0x1a1d1f),
    on_primary_container: Rgb = hex(0xa8adb0),
    secondary: Rgb = hex(0x7fbbb3),
    on_secondary: Rgb = hex(0x101315),
    secondary_container: Rgb = hex(0x1a1d1f),
    on_secondary_container: Rgb = hex(0xa8adb0),
    tertiary: Rgb = hex(0xde6145),
    on_tertiary: Rgb = hex(0x101315),
    tertiary_container: Rgb = hex(0x1a1d1f),
    on_tertiary_container: Rgb = hex(0xde6145),
    @"error": Rgb = hex(0xde6145),
    on_error: Rgb = hex(0x101315),
    error_container: Rgb = hex(0x1a1d1f),
    on_error_container: Rgb = hex(0xde6145),
    outline: Rgb = hex(0x565d60),
    outline_variant: Rgb = hex(0x3d484d),
    shadow: Rgb = hex(0x000000),
    scrim: Rgb = hex(0x000000),

    /// Sets the role called `name` to `colour`. Returns false when there is
    /// no such role, so the config can warn about the key.
    pub fn setRole(self: *Palette, name: []const u8, colour: Rgb) bool {
        // One branch per field, written out by the compiler, so a new role
        // needs only a new field.
        inline for (@typeInfo(Palette).@"struct".field_names) |field_name| {
            if (std.mem.eql(u8, name, field_name)) {
                @field(self, field_name) = colour;
                return true;
            }
        }
        return false;
    }

    /// The colour of the role called `name`, or null when there is no such role.
    pub fn colourOf(self: *const Palette, name: []const u8) ?Rgb {
        inline for (@typeInfo(Palette).@"struct".field_names) |field_name| {
            if (std.mem.eql(u8, name, field_name)) return @field(self, field_name);
        }
        return null;
    }

    /// The position of the role called `name` among the palette's fields,
    /// for sets of roles; null when there is no such role.
    pub fn roleIndex(name: []const u8) ?usize {
        inline for (@typeInfo(Palette).@"struct".field_names, 0..) |field_name, index| {
            if (std.mem.eql(u8, name, field_name)) return index;
        }
        return null;
    }

    /// Sets the role at `index` (as `roleIndex` gives it) to `colour`.
    pub fn setRoleAt(self: *Palette, index: usize, colour: Rgb) void {
        inline for (@typeInfo(Palette).@"struct".field_names, 0..) |field_name, field_index| {
            if (index == field_index) @field(self, field_name) = colour;
        }
    }

    /// The name of the role at `index`.
    pub fn roleName(index: usize) []const u8 {
        inline for (@typeInfo(Palette).@"struct".field_names, 0..) |field_name, field_index| {
            if (index == field_index) return field_name;
        }
        unreachable;
    }

    /// True when `name` is a role of the palette.
    pub fn hasRole(name: []const u8) bool {
        var scratch = Palette{};
        return scratch.setRole(name, .{ .red = 0, .green = 0, .blue = 0 });
    }
};

test "a role colour is read by name" {
    const palette = Palette{};
    try std.testing.expectEqual(palette.primary, palette.colourOf("primary").?);
    try std.testing.expect(palette.colourOf("nope") == null);
}

test "the default palette keeps the reference colours" {
    const palette = Palette{};
    try std.testing.expectEqual(@as(u32, 0x17161d), palette.surface.toXrgb());
    try std.testing.expectEqual(@as(u32, 0xf5f3ff), palette.on_surface.toXrgb());
    try std.testing.expectEqual(@as(u32, 0x26242d), palette.surface_container.toXrgb());
    try std.testing.expectEqual(@as(u32, 0xe2342a), palette.primary.toXrgb());
}

test "a role is set by its name and unknown names are refused" {
    var palette = Palette{};
    const blue = hex(0x3060a0);
    try std.testing.expect(palette.setRole("on_primary_container", blue));
    try std.testing.expect(palette.setRole("error", blue));
    try std.testing.expectEqual(blue, palette.on_primary_container);
    try std.testing.expectEqual(blue, palette.@"error");
    try std.testing.expect(!palette.setRole("onSurface", blue));
    try std.testing.expect(!Palette.hasRole("source"));
    try std.testing.expect(Palette.hasRole("scrim"));
}

test "roles have indices that round-trip to names and fields" {
    try std.testing.expectEqual(@as(?usize, 0), Palette.roleIndex("surface"));
    try std.testing.expectEqual(@as(?usize, null), Palette.roleIndex("onSurface"));
    const index = Palette.roleIndex("outline").?;
    try std.testing.expectEqualStrings("outline", Palette.roleName(index));
    var palette = Palette{};
    palette.setRoleAt(index, hex(0x010203));
    try std.testing.expectEqual(hex(0x010203), palette.outline);
    try std.testing.expectEqual(role_count, @typeInfo(Palette).@"struct".field_names.len);
}

test "mix runs from one colour to the other" {
    const black = hex(0x000000);
    const white = hex(0xffffff);
    try std.testing.expectEqual(black, black.mix(white, 0));
    try std.testing.expectEqual(white, black.mix(white, full_amount));
    try std.testing.expectEqual(hex(0x7f7f7f), black.mix(white, 127));
    try std.testing.expectEqual(hex(0x808080), white.mix(black, 127));
}

test "mixFraction clamps and matches mix at the ends" {
    const black = Rgb{ .red = 0, .green = 0, .blue = 0 };
    const white = Rgb{ .red = 255, .green = 255, .blue = 255 };
    try std.testing.expectEqual(black, black.mixFraction(white, -1));
    try std.testing.expectEqual(white, black.mixFraction(white, 2));
    try std.testing.expectEqual(black.mix(white, 128), black.mixFraction(white, 0.5));
}

test "a colour packs into an XRGB pixel" {
    const colour: Rgb = .{ .red = 0x12, .green = 0x34, .blue = 0x56 };
    try std.testing.expectEqual(@as(u32, 0x00123456), colour.toXrgb());
}

test "an XRGB pixel unpacks into a colour" {
    const colour = Rgb.fromXrgb(0xff123456);
    try std.testing.expectEqual(Rgb{ .red = 0x12, .green = 0x34, .blue = 0x56 }, colour);
}

test "parseHex reads #rrggbb in either case" {
    try std.testing.expectEqual(Rgb{ .red = 0x30, .green = 0x60, .blue = 0xa0 }, Rgb.parseHex("#3060a0").?);
    try std.testing.expectEqual(Rgb{ .red = 0xab, .green = 0xcd, .blue = 0xef }, Rgb.parseHex("#ABcdEF").?);
}

test "parseHex rejects malformed colours" {
    try std.testing.expectEqual(@as(?Rgb, null), Rgb.parseHex(""));
    try std.testing.expectEqual(@as(?Rgb, null), Rgb.parseHex("3060a0"));
    try std.testing.expectEqual(@as(?Rgb, null), Rgb.parseHex("#3060a"));
    try std.testing.expectEqual(@as(?Rgb, null), Rgb.parseHex("#3060zz"));
    try std.testing.expectEqual(@as(?Rgb, null), Rgb.parseHex("#+06000"));
}
