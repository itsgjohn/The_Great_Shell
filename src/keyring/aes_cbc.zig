// SPDX-License-Identifier: GPL-3.0-or-later
//! AES-128 in CBC mode with PKCS#7 padding, the cipher of the keyring's
//! `sx-aes-1` exchange (gcr pads with `egg_padding_pkcs7_pad`, so a text
//! that already fills whole blocks still gets one more block of padding).

const std = @import("std");
const Aes128 = std.crypto.core.aes.Aes128;

/// The AES block size, which is also the IV size and the padding unit.
pub const block_length = 16;
/// AES-128 takes a 16-byte key.
pub const key_length = 16;

/// Why a ciphertext could not be decrypted.
pub const CipherError = error{ OutputTooSmall, BadCiphertextLength, BadPadding };

/// How long the ciphertext of `plain_length` bytes is: always at least one
/// byte of padding, at most a whole block.
pub fn cipherLength(plain_length: usize) usize {
    return (plain_length / block_length + 1) * block_length;
}

/// Pads `plain` and encrypts it into `output`, returning the filled part.
pub fn encrypt(key: [key_length]u8, iv: [block_length]u8, plain: []const u8, output: []u8) CipherError![]u8 {
    const total = cipherLength(plain.len);
    if (output.len < total) return error.OutputTooSmall;
    const pad_byte: u8 = @intCast(total - plain.len);
    @memcpy(output[0..plain.len], plain);
    @memset(output[plain.len..total], pad_byte);

    const context = Aes128.initEnc(key);
    var chain = iv;
    var offset: usize = 0;
    while (offset < total) : (offset += block_length) {
        const block = output[offset..][0..block_length];
        for (block, chain) |*byte, previous| byte.* ^= previous;
        context.encrypt(block, block);
        chain = block.*;
    }
    return output[0..total];
}

/// Decrypts `ciphertext` into `output` and strips the padding, returning
/// the plain text. On a padding error `output` is zeroed, as it may hold
/// most of a secret.
pub fn decrypt(key: [key_length]u8, iv: [block_length]u8, ciphertext: []const u8, output: []u8) CipherError![]u8 {
    if (ciphertext.len == 0 or ciphertext.len % block_length != 0) return error.BadCiphertextLength;
    if (output.len < ciphertext.len) return error.OutputTooSmall;

    const context = Aes128.initDec(key);
    var chain = iv;
    var offset: usize = 0;
    while (offset < ciphertext.len) : (offset += block_length) {
        const sealed = ciphertext[offset..][0..block_length];
        const block = output[offset..][0..block_length];
        context.decrypt(block, sealed);
        for (block, chain) |*byte, previous| byte.* ^= previous;
        chain = sealed.*;
    }
    const plain_length = unpaddedLength(output[0..ciphertext.len]) catch |err| {
        std.crypto.secureZero(u8, output[0..ciphertext.len]);
        return err;
    };
    return output[0..plain_length];
}

// The length before the PKCS#7 padding, checking every padding byte.
fn unpaddedLength(padded: []const u8) CipherError!usize {
    const pad_byte = padded[padded.len - 1];
    if (pad_byte == 0 or pad_byte > block_length) return error.BadPadding;
    for (padded[padded.len - pad_byte ..]) |byte| {
        if (byte != pad_byte) return error.BadPadding;
    }
    return padded.len - pad_byte;
}

fn hexBytes(comptime hex: []const u8) [hex.len / 2]u8 {
    var bytes: [hex.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&bytes, hex) catch unreachable;
    return bytes;
}

test "CBC matches the NIST SP 800-38A vectors (F.2.1)" {
    const key = hexBytes("2b7e151628aed2a6abf7158809cf4f3c");
    const iv = hexBytes("000102030405060708090a0b0c0d0e0f");
    const plain = hexBytes("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51");
    const expected = hexBytes("7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b2");
    var output: [48]u8 = undefined;
    const sealed = try encrypt(key, iv, &plain, &output);
    // Two whole blocks of text get a third block of padding after them.
    try std.testing.expectEqual(@as(usize, 48), sealed.len);
    try std.testing.expectEqualSlices(u8, &expected, sealed[0..32]);
}

test "PKCS#7 pads 1 to 16 bytes and round trips" {
    const key: [key_length]u8 = @splat(3);
    const iv: [block_length]u8 = @splat(9);
    const lengths = [_]usize{ 0, 1, 15, 16, 17 };
    const text: [17]u8 = @splat('z');
    for (lengths) |length| {
        var sealed_buffer: [48]u8 = undefined;
        const sealed = try encrypt(key, iv, text[0..length], &sealed_buffer);
        try std.testing.expectEqual(cipherLength(length), sealed.len);
        try std.testing.expect(sealed.len > length);
        var plain_buffer: [48]u8 = undefined;
        try std.testing.expectEqualSlices(u8, text[0..length], try decrypt(key, iv, sealed, &plain_buffer));
    }
}

test "bad lengths and bad padding are refused" {
    const key: [key_length]u8 = @splat(3);
    const iv: [block_length]u8 = @splat(9);
    var output: [32]u8 = undefined;
    try std.testing.expectError(error.BadCiphertextLength, decrypt(key, iv, &.{ 1, 2, 3 }, &output));
    try std.testing.expectError(error.BadCiphertextLength, decrypt(key, iv, &.{}, &output));
    // Decrypting under the wrong key leaves garbage where the padding was.
    var sealed_buffer: [16]u8 = undefined;
    const sealed = try encrypt(key, iv, "secret", &sealed_buffer);
    const other_key: [key_length]u8 = @splat(4);
    try std.testing.expectError(error.BadPadding, decrypt(other_key, iv, sealed, &output));
    try std.testing.expect(std.mem.allEqual(u8, output[0..16], 0));
}
