// SPDX-License-Identifier: GPL-3.0-or-later
//! The wire form of the keyring's `sx-aes-1` secret exchange: a GLib key
//! file with one `[sx-aes-1]` group whose `public`, `secret` and `iv` values
//! are base64. Only that form is written; reading is lenient about spaces
//! and comments, as GLib is, but insists on the group header.

const std = @import("std");

/// The protocol name, which is also the key file's group.
pub const protocol_name = "sx-aes-1";
const group_header = "[" ++ protocol_name ++ "]";

/// Room for a whole exchange string: our longest one carries a 192-byte
/// public key, a 528-byte ciphertext and a 16-byte IV, all base64.
pub const wire_capacity = 1536;

/// Why a wire string could not be read or written.
pub const WireError = error{ MissingGroup, WireTooLong, BadBase64, ValueTooLong };

/// An exchange string, kept inside its owner. Ends with a 0 byte so it can
/// go on the bus as is.
pub const Wire = struct {
    bytes: [wire_capacity]u8 = undefined,
    len: usize = 0,

    /// The text without the closing 0 byte.
    pub fn slice(self: *const Wire) [:0]const u8 {
        return self.bytes[0..self.len :0];
    }

    /// Starts the string with the group header.
    pub fn begin(self: *Wire) WireError!void {
        self.len = 0;
        try self.append(group_header ++ "\n");
    }

    /// Adds `key=<base64 of value>` on its own line.
    pub fn addBase64(self: *Wire, key: []const u8, value: []const u8) WireError!void {
        const encoder = std.base64.standard.Encoder;
        const needed = key.len + 1 + encoder.calcSize(value.len) + 1;
        // One byte stays free for the closing 0.
        if (self.len + needed >= wire_capacity) return error.WireTooLong;
        try self.append(key);
        try self.append("=");
        const encoded = encoder.encode(self.bytes[self.len..], value);
        self.len += encoded.len;
        try self.append("\n");
    }

    fn append(self: *Wire, text: []const u8) WireError!void {
        if (self.len + text.len >= wire_capacity) return error.WireTooLong;
        @memcpy(self.bytes[self.len..][0..text.len], text);
        self.len += text.len;
        self.bytes[self.len] = 0;
    }
};

/// The values of a received exchange string, still base64. They borrow
/// from the text they were read from; null when the key was not there.
pub const Fields = struct {
    public: ?[]const u8 = null,
    secret: ?[]const u8 = null,
    iv: ?[]const u8 = null,
};

/// Reads the values out of `text`. Unknown keys, blank lines and `#`
/// comments are skipped; a string without the `[sx-aes-1]` group is
/// refused, as gcr refuses it.
pub fn parse(text: []const u8) WireError!Fields {
    var fields = Fields{};
    var seen_group = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw_line| {
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (line[0] == '[') {
            seen_group = seen_group or std.mem.eql(u8, line, group_header);
            continue;
        }
        const separator = std.mem.indexOfScalar(u8, line, '=') orelse continue;
        const key = std.mem.trim(u8, line[0..separator], " \t");
        const value = std.mem.trim(u8, line[separator + 1 ..], " \t");
        if (std.mem.eql(u8, key, "public")) fields.public = value;
        if (std.mem.eql(u8, key, "secret")) fields.secret = value;
        if (std.mem.eql(u8, key, "iv")) fields.iv = value;
    }
    if (!seen_group) return error.MissingGroup;
    return fields;
}

/// Decodes base64 `text` into `destination` and returns the filled part.
pub fn decodeBase64(text: []const u8, destination: []u8) WireError![]u8 {
    const decoder = std.base64.standard.Decoder;
    const size = decoder.calcSizeForSlice(text) catch return error.BadBase64;
    if (size > destination.len) return error.ValueTooLong;
    decoder.decode(destination[0..size], text) catch return error.BadBase64;
    return destination[0..size];
}

test "a written exchange string reads back" {
    var wire = Wire{};
    try wire.begin();
    try wire.addBase64("public", "\x01\x02\x03");
    try wire.addBase64("iv", "abcd");
    try std.testing.expectEqualStrings("[sx-aes-1]\npublic=AQID\niv=YWJjZA==\n", wire.slice());

    const fields = try parse(wire.slice());
    try std.testing.expectEqualStrings("AQID", fields.public.?);
    try std.testing.expectEqualStrings("YWJjZA==", fields.iv.?);
    try std.testing.expect(fields.secret == null);
    var buffer: [8]u8 = undefined;
    try std.testing.expectEqualStrings("abcd", try decodeBase64(fields.iv.?, &buffer));
}

test "parsing tolerates spaces and comments like GLib" {
    const fields = try parse("# from gcr\r\n[sx-aes-1]\r\n public = AQID \r\nother=1\n");
    try std.testing.expectEqualStrings("AQID", fields.public.?);
}

test "a string without the group is refused" {
    try std.testing.expectError(error.MissingGroup, parse("public=AQID\n"));
    try std.testing.expectError(error.MissingGroup, parse("[other]\npublic=AQID\n"));
}

test "bad or oversized base64 is refused" {
    var buffer: [2]u8 = undefined;
    try std.testing.expectError(error.BadBase64, decodeBase64("not base64!", &buffer));
    try std.testing.expectError(error.ValueTooLong, decodeBase64("YWJjZA==", &buffer));
}

test "a value that does not fit is refused" {
    var wire = Wire{};
    try wire.begin();
    const big: [wire_capacity]u8 = @splat(7);
    try std.testing.expectError(error.WireTooLong, wire.addBase64("secret", &big));
}
