// SPDX-License-Identifier: GPL-3.0-or-later
//! The clipboard's MIME rules: which offered types the history knows, which
//! one it reads from a new selection (or why it skips it), and which types it
//! offers when it puts an entry back. Plain Zig, so the rules are testable.

const std = @import("std");

/// What an entry holds.
pub const Kind = enum { text, image };

/// The MIME types the clipboard cares about; every other offered type is
/// ignored.
pub const Mime = enum {
    text_utf8,
    text_plain,
    utf8_string,
    string,
    text,
    image_png,
    /// Set by password managers (KeePassXC, KDE) on secrets. Its data is
    /// `secret`; the shell skips any offer that carries the type at all, so a
    /// secret is never read, not even to look at the hint.
    password_hint,
    /// Offered only by the shell's own re-set selections, so it can ignore
    /// them instead of storing its own entries again.
    own_marker,

    /// The type's name on the wire.
    pub fn name(self: Mime) [:0]const u8 {
        return switch (self) {
            .text_utf8 => "text/plain;charset=utf-8",
            .text_plain => "text/plain",
            .utf8_string => "UTF8_STRING",
            .string => "STRING",
            .text => "TEXT",
            .image_png => "image/png",
            .password_hint => "x-kde-passwordManagerHint",
            .own_marker => "application/x-ryoku-shell-history",
        };
    }

    /// The known type named `text`, or null.
    pub fn fromName(text: []const u8) ?Mime {
        for (std.enums.values(Mime)) |mime| {
            if (std.mem.eql(u8, mime.name(), text)) return mime;
        }
        return null;
    }
};

/// The known types one offer carries.
pub const MimeSet = std.EnumSet(Mime);

/// Why a selection is not stored.
pub const SkipReason = enum {
    /// The shell itself set it from the history.
    own,
    /// A password manager marked it secret.
    secret,
    /// It has no text, or no PNG while images are on.
    unsupported,
    /// Its data was larger than `max_entry_bytes`.
    too_large,
    /// Its owner did not finish sending in time.
    timeout,
    /// Reading it failed or it was empty.
    unreadable,
};

/// What to do with a new selection.
pub const Choice = union(enum) {
    take: Mime,
    skip: SkipReason,
};

/// Text types in order of preference: UTF-8 first.
const text_preference = [_]Mime{ .text_utf8, .text_plain, .utf8_string, .string, .text };

/// Types offered for a text entry put back on the clipboard.
const text_offers = [_]Mime{ .text_utf8, .text_plain, .utf8_string, .string, .text, .own_marker };
/// Types offered for an image entry put back on the clipboard.
const image_offers = [_]Mime{ .image_png, .own_marker };

/// Picks the type to read from an offer carrying `offered`.
pub fn choose(offered: MimeSet, images: bool) Choice {
    if (offered.contains(.own_marker)) return .{ .skip = .own };
    if (offered.contains(.password_hint)) return .{ .skip = .secret };
    for (text_preference) |mime| {
        if (offered.contains(mime)) return .{ .take = mime };
    }
    if (images and offered.contains(.image_png)) return .{ .take = .image_png };
    return .{ .skip = .unsupported };
}

/// What an entry read as `mime` holds.
pub fn kindOf(mime: Mime) Kind {
    return if (mime == .image_png) .image else .text;
}

/// The types to offer when an entry of `kind` becomes the selection again.
pub fn offersFor(kind: Kind) []const Mime {
    return switch (kind) {
        .text => &text_offers,
        .image => &image_offers,
    };
}

test "UTF-8 text wins over other text and images" {
    const choice = choose(MimeSet.initMany(&.{ .image_png, .string, .text_utf8 }), true);
    try std.testing.expectEqual(Choice{ .take = .text_utf8 }, choice);
    try std.testing.expectEqual(Choice{ .take = .string }, choose(MimeSet.initMany(&.{.string}), true));
}

test "a PNG is taken only while images are on" {
    try std.testing.expectEqual(Choice{ .take = .image_png }, choose(MimeSet.initMany(&.{.image_png}), true));
    try std.testing.expectEqual(Choice{ .skip = .unsupported }, choose(MimeSet.initMany(&.{.image_png}), false));
    try std.testing.expectEqual(Choice{ .skip = .unsupported }, choose(MimeSet.empty, true));
}

test "the secret hint skips the offer even with text" {
    try std.testing.expectEqual(Choice{ .skip = .secret }, choose(MimeSet.initMany(&.{ .text_utf8, .password_hint }), true));
}

test "the shell's own selection is skipped" {
    try std.testing.expectEqual(Choice{ .skip = .own }, choose(MimeSet.initMany(offersFor(.text)), true));
    try std.testing.expectEqual(Choice{ .skip = .own }, choose(MimeSet.initMany(offersFor(.image)), true));
}

test "names map back to their type" {
    try std.testing.expectEqual(Mime.text_utf8, Mime.fromName("text/plain;charset=utf-8").?);
    try std.testing.expectEqual(Mime.password_hint, Mime.fromName("x-kde-passwordManagerHint").?);
    try std.testing.expectEqual(@as(?Mime, null), Mime.fromName("text/html"));
    try std.testing.expectEqual(Kind.image, kindOf(.image_png));
    try std.testing.expectEqual(Kind.text, kindOf(.utf8_string));
}
