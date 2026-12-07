// SPDX-License-Identifier: GPL-3.0-or-later
//! The keyring's `sx-aes-1` secret exchange (gcr's GcrSecretExchange), so the
//! typed keyring password reaches gnome-keyring-daemon without crossing the
//! bus in clear. It must match gcr byte for byte:
//!   - Diffie-Hellman over the 1536-bit MODP group of RFC 3526 (group 5),
//!     generator 2; public keys go out as minimal big-endian bytes;
//!   - the shared secret is left-padded with zeros to 192 bytes, then
//!     HKDF-SHA256 (salt of 32 zero bytes, empty info) gives a 16-byte key;
//!   - the secret is AES-128-CBC with PKCS#7 padding under a random IV.
//! The wire form is in `exchange_wire.zig`, the cipher in `aes_cbc.zig`.

const std = @import("std");
const aes_cbc = @import("aes_cbc.zig");
const exchange_wire = @import("exchange_wire.zig");

/// An exchange string; see `exchange_wire.zig`.
pub const Wire = exchange_wire.Wire;
pub const wire_capacity = exchange_wire.wire_capacity;
const HkdfSha256 = std.crypto.kdf.hkdf.HkdfSha256;

/// The group prime's size in bits and bytes.
const prime_bits = 1536;
pub const prime_length = prime_bits / 8;
const Modulus = std.crypto.ff.Modulus(prime_bits);
const generator = 2;

/// The RFC 3526 1536-bit MODP prime, as gcr's `dh_group_1536_prime`.
const prime_hex =
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1" ++
    "29024E088A67CC74020BBEA63B139B22514A08798E3404DD" ++
    "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245" ++
    "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED" ++
    "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3D" ++
    "C2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F" ++
    "83655D23DCA3AD961C62F356208552BB9ED529077096966D" ++
    "670C354E4ABC9804F1746C08CA237327FFFFFFFFFFFFFFFF";
const prime_bytes: [prime_length]u8 = hexBytes(prime_hex);

/// The longest secret the shell sends; a keyring password is far shorter.
pub const max_secret_length = 512;
/// Room for any secret a peer may send: its ciphertext's length.
pub const secret_capacity = aes_cbc.cipherLength(max_secret_length);

/// Why an exchange failed.
pub const ExchangeError = error{ MissingPublicKey, BadPublicKey, NotDerived, MissingIv, SecretTooLong } ||
    exchange_wire.WireError || aes_cbc.CipherError || std.Io.RandomSecureError;

/// A secret in a fixed buffer that is zeroed when cleared. Never log it.
pub const SecretBuffer = struct {
    bytes: [secret_capacity]u8 = @splat(0),
    len: usize = 0,

    /// The secret. Borrows from `self`.
    pub fn slice(self: *const SecretBuffer) []const u8 {
        return self.bytes[0..self.len];
    }

    /// Replaces the secret with `text`.
    pub fn set(self: *SecretBuffer, text: []const u8) ExchangeError!void {
        if (text.len > max_secret_length) return error.SecretTooLong;
        self.clear();
        @memcpy(self.bytes[0..text.len], text);
        self.len = text.len;
    }

    /// Zeroes the whole buffer.
    pub fn clear(self: *SecretBuffer) void {
        std.crypto.secureZero(u8, &self.bytes);
        self.len = 0;
    }
};

/// One side of an exchange. Call `deinit` to zero the keys.
pub const SecretExchange = struct {
    private_key: [prime_length]u8,
    /// Our public key, left-padded to the prime's length.
    public_key: [prime_length]u8,
    /// The AES key, valid once `derived`.
    key: [aes_cbc.key_length]u8 = @splat(0),
    derived: bool = false,

    /// A new side with a random private key.
    pub fn generate(io: std.Io) ExchangeError!SecretExchange {
        var private_key: [prime_length]u8 = undefined;
        defer std.crypto.secureZero(u8, &private_key);
        try io.randomSecure(&private_key);
        // Clearing the top bit keeps the exponent below the prime; any
        // exponent in range interoperates with gcr.
        private_key[0] &= 0x7f;
        private_key[prime_length - 1] |= 0x02;
        return fromPrivateKey(private_key);
    }

    /// A side with a given private key (big-endian, at least 2), for tests
    /// with known answers.
    pub fn fromPrivateKey(private_key: [prime_length]u8) ExchangeError!SecretExchange {
        const modulus = primeModulus();
        const base = Modulus.Fe.fromPrimitive(u8, modulus, generator) catch unreachable;
        const public = modulus.powWithEncodedExponent(base, &private_key, .big) catch return error.BadPublicKey;
        var exchange = SecretExchange{ .private_key = private_key, .public_key = undefined };
        public.toBytes(&exchange.public_key, .big) catch unreachable;
        return exchange;
    }

    /// Zeroes the private key and the derived key.
    pub fn deinit(self: *SecretExchange) void {
        std.crypto.secureZero(u8, &self.private_key);
        std.crypto.secureZero(u8, &self.key);
        self.derived = false;
    }

    /// Writes the opening string: our public key and nothing else.
    pub fn begin(self: *const SecretExchange, wire: *Wire) ExchangeError!void {
        try wire.begin();
        try wire.addBase64("public", self.minimalPublicKey());
    }

    /// Reads a string from the peer: derives the key from their public key
    /// the first time, then decrypts a secret if the string has one. Returns
    /// true when `secret` was filled.
    pub fn receive(self: *SecretExchange, text: []const u8, secret: *SecretBuffer) ExchangeError!bool {
        const fields = try exchange_wire.parse(text);
        if (!self.derived) try self.derive(fields.public orelse return error.MissingPublicKey);
        const sealed_text = fields.secret orelse return false;

        var iv_buffer: [aes_cbc.block_length]u8 = undefined;
        const iv = try exchange_wire.decodeBase64(fields.iv orelse return error.MissingIv, &iv_buffer);
        if (iv.len != aes_cbc.block_length) return error.MissingIv;
        var sealed_buffer: [secret_capacity]u8 = undefined;
        const sealed = try exchange_wire.decodeBase64(sealed_text, &sealed_buffer);
        secret.clear();
        const plain = try aes_cbc.decrypt(self.key, iv_buffer, sealed, &secret.bytes);
        secret.len = plain.len;
        return true;
    }

    /// Writes a reply: our public key and, when `secret` is not null, the
    /// secret encrypted under a fresh random IV. `receive` must have run.
    pub fn send(self: *const SecretExchange, io: std.Io, secret: ?[]const u8, wire: *Wire) ExchangeError!void {
        var iv: [aes_cbc.block_length]u8 = undefined;
        try io.randomSecure(&iv);
        return self.sendWithIv(iv, secret, wire);
    }

    fn sendWithIv(self: *const SecretExchange, iv: [aes_cbc.block_length]u8, secret: ?[]const u8, wire: *Wire) ExchangeError!void {
        if (!self.derived) return error.NotDerived;
        try self.begin(wire);
        const plain = secret orelse return;
        if (plain.len > max_secret_length) return error.SecretTooLong;
        var sealed_buffer: [secret_capacity]u8 = undefined;
        const sealed = try aes_cbc.encrypt(self.key, iv, plain, &sealed_buffer);
        try wire.addBase64("secret", sealed);
        try wire.addBase64("iv", &iv);
    }

    // DH with the peer's public key, then HKDF down to the AES key.
    fn derive(self: *SecretExchange, peer_text: []const u8) ExchangeError!void {
        var peer_buffer: [prime_length]u8 = undefined;
        const peer_bytes = try exchange_wire.decodeBase64(peer_text, &peer_buffer);
        var peer_padded: [prime_length]u8 = @splat(0);
        @memcpy(peer_padded[prime_length - peer_bytes.len ..], peer_bytes);
        if (!isUsablePeerKey(&peer_padded)) return error.BadPublicKey;

        const modulus = primeModulus();
        const peer = Modulus.Fe.fromBytes(modulus, &peer_padded, .big) catch return error.BadPublicKey;
        const shared = modulus.powWithEncodedExponent(peer, &self.private_key, .big) catch return error.BadPublicKey;
        var shared_bytes: [prime_length]u8 = undefined;
        defer std.crypto.secureZero(u8, &shared_bytes);
        shared.toBytes(&shared_bytes, .big) catch unreachable;

        const zero_salt: [HkdfSha256.prk_length]u8 = @splat(0);
        var pseudo_random_key = HkdfSha256.extract(&zero_salt, &shared_bytes);
        defer std.crypto.secureZero(u8, &pseudo_random_key);
        HkdfSha256.expand(&self.key, "", pseudo_random_key);
        self.derived = true;
    }

    // gcr sends the public key without leading zero bytes.
    fn minimalPublicKey(self: *const SecretExchange) []const u8 {
        var start: usize = 0;
        while (start + 1 < prime_length and self.public_key[start] == 0) start += 1;
        return self.public_key[start..];
    }
};

fn primeModulus() Modulus {
    // The prime is a valid odd modulus; this cannot fail.
    return Modulus.fromBytes(&prime_bytes, .big) catch unreachable;
}

// Refuses 0, 1, p-1 and anything at or above p: such keys would make the
// shared secret predictable.
fn isUsablePeerKey(peer: *const [prime_length]u8) bool {
    if (std.mem.order(u8, peer, &prime_bytes) != .lt) return false;
    var prime_minus_one = prime_bytes;
    prime_minus_one[prime_length - 1] -= 1;
    if (std.mem.eql(u8, peer, &prime_minus_one)) return false;
    const below_two = std.mem.allEqual(u8, peer[0 .. prime_length - 1], 0) and peer[prime_length - 1] <= 1;
    return !below_two;
}

fn hexBytes(comptime hex: []const u8) [hex.len / 2]u8 {
    @setEvalBranchQuota(10_000);
    var bytes: [hex.len / 2]u8 = undefined;
    _ = std.fmt.hexToBytes(&bytes, hex) catch unreachable;
    return bytes;
}

fn paddedPrivateKey(fill: u8, count: usize) [prime_length]u8 {
    var key: [prime_length]u8 = @splat(0);
    @memset(key[prime_length - count ..], fill);
    return key;
}

// Runs the exchange the way gcr does: the prompter begins, the client
// answers with its public key, the prompter seals the secret.
fn handshake(prompter: *SecretExchange, client: *SecretExchange) !void {
    var wire = Wire{};
    var unused = SecretBuffer{};
    try prompter.begin(&wire);
    try std.testing.expect(!try client.receive(wire.slice(), &unused));
    try client.send(std.testing.io, null, &wire);
    try std.testing.expect(!try prompter.receive(wire.slice(), &unused));
}

test "the prime is the 1536-bit MODP prime" {
    try std.testing.expectEqual(@as(u8, 0xff), prime_bytes[0]);
    try std.testing.expectEqual(@as(u8, 0xff), prime_bytes[prime_length - 1]);
    _ = primeModulus();
}

test "two sides agree and a secret survives the trip" {
    const secrets = [_][]const u8{ "hunter2", "", "a", "xxxxxxxxxxxxxxxx", "pâsswörd with spaces" };
    for (secrets) |text| {
        var prompter = try SecretExchange.generate(std.testing.io);
        defer prompter.deinit();
        var client = try SecretExchange.generate(std.testing.io);
        defer client.deinit();
        try handshake(&prompter, &client);
        try std.testing.expectEqualSlices(u8, &prompter.key, &client.key);

        var wire = Wire{};
        try prompter.send(std.testing.io, text, &wire);
        var received = SecretBuffer{};
        defer received.clear();
        try std.testing.expect(try client.receive(wire.slice(), &received));
        try std.testing.expectEqualStrings(text, received.slice());
    }
}

test "known private keys give the known public key and AES key" {
    // Expected values computed separately (Python: pow, hmac, hashlib).
    var prompter = try SecretExchange.fromPrivateKey(paddedPrivateKey(0x11, 32));
    defer prompter.deinit();
    var client = try SecretExchange.fromPrivateKey(paddedPrivateKey(0x22, 32));
    defer client.deinit();

    var public_hash: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(prompter.minimalPublicKey(), &public_hash, .{});
    try std.testing.expectEqualSlices(u8, &hexBytes("60207fe0dba8e2122a1aa49fde824c7417965bca821ae072cb76491d64384b7e"), &public_hash);

    try handshake(&prompter, &client);
    const expected_key = hexBytes("7ca23941c19f4fc1eb339dfc836dab6f");
    try std.testing.expectEqualSlices(u8, &expected_key, &prompter.key);
    try std.testing.expectEqualSlices(u8, &expected_key, &client.key);
}

test "a fixed IV gives the CBC ciphertext of the derived key" {
    var prompter = try SecretExchange.fromPrivateKey(paddedPrivateKey(0x11, 32));
    defer prompter.deinit();
    var client = try SecretExchange.fromPrivateKey(paddedPrivateKey(0x22, 32));
    defer client.deinit();
    try handshake(&prompter, &client);

    const iv: [aes_cbc.block_length]u8 = @splat(0x5a);
    var wire = Wire{};
    try prompter.sendWithIv(iv, "ryoku-test", &wire);
    const fields = try exchange_wire.parse(wire.slice());
    var expected_buffer: [aes_cbc.block_length]u8 = undefined;
    const expected = try aes_cbc.encrypt(prompter.key, iv, "ryoku-test", &expected_buffer);
    var sealed_buffer: [aes_cbc.block_length]u8 = undefined;
    try std.testing.expectEqualSlices(u8, expected, try exchange_wire.decodeBase64(fields.secret.?, &sealed_buffer));
}

test "weak or missing peer keys are refused" {
    var side = try SecretExchange.generate(std.testing.io);
    defer side.deinit();
    var unused = SecretBuffer{};
    try std.testing.expectError(error.MissingPublicKey, side.receive("[sx-aes-1]\n", &unused));
    try std.testing.expectError(error.BadPublicKey, side.receive("[sx-aes-1]\npublic=AQ==\n", &unused));
    var wire = Wire{};
    try wire.begin();
    try wire.addBase64("public", &prime_bytes);
    try std.testing.expectError(error.BadPublicKey, side.receive(wire.slice(), &unused));
}

test "sending before the key is derived fails" {
    var side = try SecretExchange.generate(std.testing.io);
    defer side.deinit();
    var wire = Wire{};
    try std.testing.expectError(error.NotDerived, side.send(std.testing.io, "x", &wire));
}

test "a secret buffer is zeroed when cleared" {
    var secret = SecretBuffer{};
    try secret.set("ryoku-test");
    secret.clear();
    try std.testing.expect(std.mem.allEqual(u8, &secret.bytes, 0));
    const too_long: [max_secret_length + 1]u8 = @splat('a');
    try std.testing.expectError(error.SecretTooLong, secret.set(&too_long));
}
