const std = @import("std");
const allocation_testing = @import("allocation_testing");
const sys_crypto = @import("standard").sys.crypto;
const crypto_zx = @import("crypto_zx");
const Cipher = enum { aes128, aes256, chacha };

test "crypto AEAD operations release allocations on success authentication failure and OOM" {
    inline for (.{ Cipher.aes128, Cipher.aes256, Cipher.chacha }) |cipher| {
        try allocation_testing.checkAllAllocationFailures(std.testing.allocator, CipherCheck(cipher).run, .{});
    }
}

fn CipherCheck(comptime cipher: Cipher) type {
    return struct {
        fn run(allocator: std.mem.Allocator) !void {
            const encrypt = comptime switch (cipher) {
                .aes128 => crypto_zx.encryptAes128Gcm,
                .aes256 => crypto_zx.encryptAes256Gcm,
                .chacha => crypto_zx.encryptChaCha20Poly1305,
            };

            const decrypt = comptime switch (cipher) {
                .aes128 => crypto_zx.decryptAes128Gcm,
                .aes256 => crypto_zx.decryptAes256Gcm,
                .chacha => crypto_zx.decryptChaCha20Poly1305,
            };

            const key = @as([32]u8, @splat(7));
            const nonce = @as([12]u8, @splat(9));
            const key_bytes = key[0..if (cipher == .aes128) 16 else 32];
            const data = "resource boundary plaintext";
            const aad = "authenticated metadata";
            const encrypted = try encrypt(allocator, .{ .key = key_bytes, .nonce = &nonce, .data = data, .aad = aad });

            defer allocator.free(encrypted.ciphertext);
            defer allocator.free(encrypted.tag);

            const plain = try decrypt(allocator, .{ .key = key_bytes, .nonce = &nonce, .ciphertext = encrypted.ciphertext, .tag = encrypted.tag, .aad = aad });

            defer allocator.free(plain);

            try std.testing.expectEqualStrings(data, plain);

            var tag: [16]u8 = undefined;

            @memcpy(&tag, encrypted.tag);

            tag[0] ^= 1;

            const unexpected = decrypt(allocator, .{ .key = key_bytes, .nonce = &nonce, .ciphertext = encrypted.ciphertext, .tag = &tag, .aad = aad }) catch |err| {
                if (err == error.OutOfMemory) return err;

                try std.testing.expectEqual(error.AuthenticationFailed, err);

                return;
            };

            defer allocator.free(unexpected);

            return error.TestExpectedError;
        }
    };
}

test "crypto HMAC and derivation operations release every failed allocation" {
    inline for (.{ 256, 512 }) |bits| {
        try allocation_testing.checkAllAllocationFailures(std.testing.allocator, DerivationCheck(bits).run, .{});
    }
}

fn DerivationCheck(comptime bits: usize) type {
    return struct {
        fn run(allocator: std.mem.Allocator) !void {
            const hmac = if (bits == 256) crypto_zx.hmacSha256 else crypto_zx.hmacSha512;
            const hkdf = if (bits == 256) crypto_zx.hkdfSha256 else crypto_zx.hkdfSha512;
            const pbkdf2 = if (bits == 256) crypto_zx.pbkdf2Sha256 else crypto_zx.pbkdf2Sha512;
            const tag = try hmac(allocator, .{ .key = "key", .data = "message" });

            defer allocator.free(tag);

            const expanded = try hkdf(allocator, .{ .key = "key", .salt = "salt", .info = "info", .length = 65 });

            defer allocator.free(expanded);

            const derived = try pbkdf2(allocator, .{ .password = "password", .salt = "salt", .iterations = 2, .length = 65 });

            defer allocator.free(derived);

            try std.testing.expectEqual(@as(usize, bits / 8), tag.len);
            try std.testing.expectEqual(@as(usize, 65), expanded.len);
            try std.testing.expectEqual(@as(usize, 65), derived.len);
        }
    };
}

test "crypto blake3 one-shot and compact state snapshots match stdlib Blake3" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkBlake3OneShot, .{});
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkBlake3CompactState, .{});
}

fn checkBlake3OneShot(allocator: std.mem.Allocator) !void {
    const large_input: [2500]u8 = @splat('z');
    const inputs = [_][]const u8{ "", "hello blake3", &large_input };

    for (inputs) |input| {
        var expected: [32]u8 = undefined;

        std.crypto.hash.Blake3.hash(input, &expected, .{});

        const actual = try sys_crypto.blake3(allocator, input);

        defer allocator.free(actual);

        try std.testing.expectEqualSlices(u8, &expected, actual);
    }
}

fn checkBlake3CompactState(allocator: std.mem.Allocator) !void {
    // Short input (< 1 KiB) has stack_depth == 0 so state snapshot must be compact (107 bytes, not 1835 bytes).
    const short_state = try sys_crypto.blake3Init(allocator, "short input");

    defer allocator.free(short_state.bytes);

    try std.testing.expectEqual(@as(usize, 107), short_state.bytes.len);

    // Multi-chunk update grows snapshot dynamically by stack_depth * 32 and matches stdlib Blake3.
    const chunk: [2048]u8 = @splat('x');
    const updated = try sys_crypto.blake3Update(allocator, .{ .state = short_state, .data = &chunk });

    defer allocator.free(updated.bytes);

    try std.testing.expect(updated.bytes.len > short_state.bytes.len);
    try std.testing.expect(updated.bytes.len < 1835);

    const actual_hex = try sys_crypto.blake3FinalHex(allocator, updated);

    defer allocator.free(actual_hex);

    var expected_hasher = std.crypto.hash.Blake3.init(.{});

    expected_hasher.update("short input");
    expected_hasher.update(&chunk);

    var expected_digest: [32]u8 = undefined;

    expected_hasher.final(&expected_digest);

    const expected_hex = std.fmt.bytesToHex(expected_digest, .lower);

    try std.testing.expectEqualStrings(&expected_hex, actual_hex);
}

test "crypto CSPRNG randomBytes and randomUuidV4 honor RFC 4122 and OOM cleanup" {
    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkCsprng, .{});
}

fn checkCsprng(allocator: std.mem.Allocator) !void {
    const empty = try sys_crypto.randomBytes(allocator, std.testing.io, 0);

    defer allocator.free(empty);

    try std.testing.expectEqual(@as(usize, 0), empty.len);

    const first = try sys_crypto.randomBytes(allocator, std.testing.io, 32);

    defer allocator.free(first);

    const second = try sys_crypto.randomBytes(allocator, std.testing.io, 32);

    defer allocator.free(second);

    try std.testing.expectEqual(@as(usize, 32), first.len);
    try std.testing.expectEqual(@as(usize, 32), second.len);
    try std.testing.expect(!std.mem.eql(u8, first, second));

    const uuid_a = try crypto_zx.randomUuidV4(allocator, std.testing.io);

    defer allocator.free(uuid_a);

    const uuid_b = try crypto_zx.randomUuidV4(allocator, std.testing.io);

    defer allocator.free(uuid_b);

    try expectValidUuidV4(uuid_a);
    try expectValidUuidV4(uuid_b);
    try std.testing.expect(!std.mem.eql(u8, uuid_a, uuid_b));
}

fn expectValidUuidV4(uuid: []const u8) !void {
    try std.testing.expectEqual(@as(usize, 36), uuid.len);
    try std.testing.expectEqual(@as(u8, '-'), uuid[8]);
    try std.testing.expectEqual(@as(u8, '-'), uuid[13]);
    try std.testing.expectEqual(@as(u8, '-'), uuid[18]);
    try std.testing.expectEqual(@as(u8, '-'), uuid[23]);
    try std.testing.expectEqual(@as(u8, '4'), uuid[14]);
    try std.testing.expect(uuid[19] == '8' or uuid[19] == '9' or uuid[19] == 'a' or uuid[19] == 'b');

    for (uuid, 0..) |ch, index| {
        if (index == 8 or index == 13 or index == 18 or index == 23) continue;
        try std.testing.expect((ch >= '0' and ch <= '9') or (ch >= 'a' and ch <= 'f'));
    }
}

test "crypto sha256 hardware backend matches stdlib Sha256 across boundaries" {
    const Sha256 = @import("standard").Sha256;
    var long: [4096]u8 = undefined;

    for (&long, 0..) |*byte, index| byte.* = @truncate(index *% 31 +% 7);

    const samples = [_][]const u8{ "", "abc", long[0..63], long[0..64], long[0..65], &long };

    for (samples) |sample| {
        var expected: [32]u8 = undefined;
        var actual: [32]u8 = undefined;

        std.crypto.hash.sha2.Sha256.hash(sample, &expected, .{});
        Sha256.hash(sample, &actual, .{});

        try std.testing.expectEqualSlices(u8, &expected, &actual);

        const heap_digest = try crypto_zx.sha256(std.testing.allocator, sample);

        defer std.testing.allocator.free(heap_digest);

        try std.testing.expectEqualSlices(u8, &expected, heap_digest);
    }

    var expected_stream = std.crypto.hash.sha2.Sha256.init(.{});
    var actual_stream = Sha256.init(.{});
    const parts = [_][]const u8{ long[0..0], long[0..1], long[1..18], long[18..82], long[82..211], long[211..911], long[911..1911], long[1911..] };

    for (parts) |part| {
        expected_stream.update(part);
        actual_stream.update(part);
    }

    const expected_final = expected_stream.finalResult();
    const actual_final = actual_stream.finalResult();

    try std.testing.expectEqualSlices(u8, &expected_final, &actual_final);

    const parts_digest = try crypto_zx.sha256Parts(std.testing.allocator, &parts);

    defer std.testing.allocator.free(parts_digest);

    try std.testing.expectEqualSlices(u8, &expected_final, parts_digest);
}

test "crypto pure-ZX sha512, timingSafeEqual, verifyHmac, and scrypt match RFC vectors and errors" {
    var expected_512: [64]u8 = undefined;

    std.crypto.hash.sha2.Sha512.hash("abc", &expected_512, .{});

    const actual_512 = try crypto_zx.sha512(std.testing.allocator, "abc");

    defer std.testing.allocator.free(actual_512);

    try std.testing.expectEqualSlices(u8, &expected_512, actual_512);
    try std.testing.expect(try crypto_zx.timingSafeEqual(.{ .left = "abc", .right = "abc" }));
    try std.testing.expect(!(try crypto_zx.timingSafeEqual(.{ .left = "abc", .right = "abd" })));
    try std.testing.expectError(error.LengthMismatch, crypto_zx.timingSafeEqual(.{ .left = "a", .right = "ab" }));

    const tag256 = try crypto_zx.hmacSha256(std.testing.allocator, .{ .key = "key", .data = "msg" });

    defer std.testing.allocator.free(tag256);

    try std.testing.expect(try crypto_zx.verifyHmacSha256(.{ .key = "key", .data = "msg", .tag = tag256 }));

    tag256[0] ^= 1;

    try std.testing.expect(!(try crypto_zx.verifyHmacSha256(.{ .key = "key", .data = "msg", .tag = tag256 })));
    try std.testing.expectError(error.InvalidTagLength, crypto_zx.verifyHmacSha256(.{ .key = "key", .data = "msg", .tag = tag256[0..16] }));

    const tag512 = try crypto_zx.hmacSha512(std.testing.allocator, .{ .key = "key", .data = "msg" });

    defer std.testing.allocator.free(tag512);

    try std.testing.expect(try crypto_zx.verifyHmacSha512(.{ .key = "key", .data = "msg", .tag = tag512 }));

    tag512[0] ^= 1;

    try std.testing.expect(!(try crypto_zx.verifyHmacSha512(.{ .key = "key", .data = "msg", .tag = tag512 })));
    try std.testing.expectError(error.InvalidTagLength, crypto_zx.verifyHmacSha512(.{ .key = "key", .data = "msg", .tag = tag512[0..32] }));

    // RFC 7914 test vector 1: password="", salt="", N=16, r=1, p=1, dkLen=64
    var expected_scrypt: [64]u8 = undefined;

    try std.crypto.pwhash.scrypt.kdf(std.testing.allocator, &expected_scrypt, "", "", .{ .ln = 4, .r = 1, .p = 1 });

    const actual_scrypt = try crypto_zx.scrypt(std.testing.allocator, .{
        .password = "",
        .salt = "",
        .cost = 16,
        .block_size = 1,
        .parallelism = 1,
        .length = 64,
        .max_memory = 1024 * 1024,
    });

    defer std.testing.allocator.free(actual_scrypt);

    try std.testing.expectEqualSlices(u8, &expected_scrypt, actual_scrypt);

    try std.testing.expectError(error.InvalidCost, crypto_zx.scrypt(std.testing.allocator, .{
        .password = "", .salt = "", .cost = 3, .block_size = 1, .parallelism = 1, .length = 16, .max_memory = 1024 * 1024,
    }));

    try std.testing.expectError(error.InvalidParameters, crypto_zx.scrypt(std.testing.allocator, .{
        .password = "", .salt = "", .cost = 16, .block_size = 0, .parallelism = 1, .length = 16, .max_memory = 1024 * 1024,
    }));

    try std.testing.expectError(error.InvalidKeyLength, crypto_zx.scrypt(std.testing.allocator, .{
        .password = "", .salt = "", .cost = 16, .block_size = 1, .parallelism = 1, .length = 0, .max_memory = 1024 * 1024,
    }));

    try std.testing.expectError(error.MemoryLimitExceeded, crypto_zx.scrypt(std.testing.allocator, .{
        .password = "", .salt = "", .cost = 16, .block_size = 1, .parallelism = 1, .length = 64, .max_memory = 100,
    }));

    try allocation_testing.checkAllAllocationFailures(std.testing.allocator, checkScryptOom, .{});
}

fn checkScryptOom(allocator: std.mem.Allocator) !void {
    const out = try crypto_zx.scrypt(allocator, .{
        .password = "pw",
        .salt = "salt",
        .cost = 16,
        .block_size = 1,
        .parallelism = 1,
        .length = 32,
        .max_memory = 1024 * 1024,
    });

    defer allocator.free(out);

    try std.testing.expectEqual(@as(usize, 32), out.len);
}

test "BLAKE3 one-shot and unaligned updates agree at block, chunk and batch boundaries" {
    const data = try std.testing.allocator.alloc(u8, 4 * 1024 * 1024 + 4096);

    defer std.testing.allocator.free(data);

    for (data, 0..) |*byte, i| byte.* = @truncate(i * 37 + i / 251);

    for ([_]usize{ 0, 1, 63, 64, 65, 1023, 1024, 1025, 4095, 4096, 4097, 8192, 16384, 16385, 65536, 131072, 524288, data.len }) |len| {
        var expected: [32]u8 = undefined;
        var actual: [32]u8 = undefined;

        std.crypto.hash.Blake3.hash(data[0..len], &expected, .{});
        sys_crypto.blake3Hash32(data[0..len], &actual);

        try std.testing.expectEqual(expected, actual);

        var h = sys_crypto.SimdBlake3.init();
        var pos: usize = 0;

        for ([_]usize{ 1, 62, 966, 9211, 0, 8193, 14335, 32768, 1, data.len }) |size| {
            const next = @min(pos + size, len);

            h.update(data[pos..next]);

            pos = next;
        }

        h.final(&actual);

        try std.testing.expectEqual(expected, actual);

        if (len < data.len) {
            const unaligned = data[1..][0..len];

            std.crypto.hash.Blake3.hash(unaligned, &expected, .{});
            sys_crypto.blake3Hash32(unaligned, &actual);

            try std.testing.expectEqual(expected, actual);
        }
    }
}
