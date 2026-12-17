const std = @import("std");

pub const default_secret: [8]u64 = .{
    0x2d358dccaa6c78a5,
    0x8bb84b93962eacc9,
    0x4b33a62ed433d4a3,
    0x4d5a2da51de1aa47,
    0xa0761d6478bd642f,
    0xe7037ed1a0b428db,
    0x90ed1765281c388c,
    0xaaaaaaaaaaaaaaaa,
};

inline fn rapidMum(a: *u64, b: *u64) void {
    const r: u128 = @as(u128, a.*) * @as(u128, b.*);
    a.* = @truncate(r);
    b.* = @truncate(r >> 64);
}

inline fn rapidMix(a: u64, b: u64) u64 {
    var x = a;
    var y = b;

    rapidMum(&x, &y);

    return x ^ y;
}

inline fn read64(p: [*]const u8) u64 {
    return std.mem.readInt(u64, p[0..8], .little);
}

inline fn read32(p: [*]const u8) u64 {
    return @as(u64, std.mem.readInt(u32, p[0..4], .little));
}

pub inline fn rapidhash(key: []const u8) u64 {
    return rapidhashWithSeed(key, 0);
}

pub inline fn rapidhashWithSeed(key: []const u8, seed_in: u64) u64 {
    return rapidhashInternal(key, seed_in, &default_secret);
}

pub inline fn rapidhashMicro(key: []const u8) u64 {
    return rapidhashMicroWithSeed(key, 0);
}

pub inline fn rapidhashMicroWithSeed(key: []const u8, seed_in: u64) u64 {
    return rapidhashMicroInternal(key, seed_in, &default_secret);
}

pub inline fn rapidhashNano(key: []const u8) u64 {
    return rapidhashNanoWithSeed(key, 0);
}

pub inline fn rapidhashNanoWithSeed(key: []const u8, seed_in: u64) u64 {
    return rapidhashNanoInternal(key, seed_in, &default_secret);
}

pub fn rapidhashInternal(key: []const u8, seed_in: u64, secret: *const [8]u64) u64 {
    var p: [*]const u8 = key.ptr;
    const len = key.len;
    var seed = seed_in ^ rapidMix(seed_in ^ secret[2], secret[1]);
    var a: u64 = 0;
    var b: u64 = 0;
    var i: usize = len;

    if (len <= 16) {
        if (len >= 4) {
            seed ^= len;

            if (len >= 8) {
                a = read64(p);
                b = read64(p + len - 8);
            } else {
                a = read32(p);
                b = read32(p + len - 4);
            }
        } else if (len > 0) {
            a = (@as(u64, p[0]) << 45) | p[len - 1];
            b = p[len >> 1];
        } else {
            a = 0;
            b = 0;
        }
    } else {
        if (len > 112) {
            var see1 = seed;
            var see2 = seed;
            var see3 = seed;
            var see4 = seed;
            var see5 = seed;
            var see6 = seed;

            while (true) {
                seed = rapidMix(read64(p) ^ secret[0], read64(p + 8) ^ seed);
                see1 = rapidMix(read64(p + 16) ^ secret[1], read64(p + 24) ^ see1);
                see2 = rapidMix(read64(p + 32) ^ secret[2], read64(p + 40) ^ see2);
                see3 = rapidMix(read64(p + 48) ^ secret[3], read64(p + 56) ^ see3);
                see4 = rapidMix(read64(p + 64) ^ secret[4], read64(p + 72) ^ see4);
                see5 = rapidMix(read64(p + 80) ^ secret[5], read64(p + 88) ^ see5);
                see6 = rapidMix(read64(p + 96) ^ secret[6], read64(p + 104) ^ see6);
                p += 112;
                i -= 112;

                if (i <= 112) break;
            }

            seed ^= see1;
            see2 ^= see3;
            see4 ^= see5;
            seed ^= see6;
            see2 ^= see4;
            seed ^= see2;
        }

        if (i > 16) {
            seed = rapidMix(read64(p) ^ secret[2], read64(p + 8) ^ seed);

            if (i > 32) {
                seed = rapidMix(read64(p + 16) ^ secret[2], read64(p + 24) ^ seed);

                if (i > 48) {
                    seed = rapidMix(read64(p + 32) ^ secret[1], read64(p + 40) ^ seed);

                    if (i > 64) {
                        seed = rapidMix(read64(p + 48) ^ secret[1], read64(p + 56) ^ seed);

                        if (i > 80) {
                            seed = rapidMix(read64(p + 64) ^ secret[2], read64(p + 72) ^ seed);

                            if (i > 96) {
                                seed = rapidMix(read64(p + 80) ^ secret[1], read64(p + 88) ^ seed);
                            }
                        }
                    }
                }
            }
        }

        a = read64(p + i - 16) ^ i;
        b = read64(p + i - 8);
    }

    a ^= secret[1];
    b ^= seed;

    rapidMum(&a, &b);

    return rapidMix(a ^ secret[7], b ^ secret[1] ^ i);
}

pub fn rapidhashMicroInternal(key: []const u8, seed_in: u64, secret: *const [8]u64) u64 {
    var p: [*]const u8 = key.ptr;
    const len = key.len;
    var seed = seed_in ^ rapidMix(seed_in ^ secret[2], secret[1]);
    var a: u64 = 0;
    var b: u64 = 0;
    var i: usize = len;

    if (len <= 16) {
        if (len >= 4) {
            seed ^= len;

            if (len >= 8) {
                a = read64(p);
                b = read64(p + len - 8);
            } else {
                a = read32(p);
                b = read32(p + len - 4);
            }
        } else if (len > 0) {
            a = (@as(u64, p[0]) << 45) | p[len - 1];
            b = p[len >> 1];
        } else {
            a = 0;
            b = 0;
        }
    } else {
        if (i > 80) {
            var see1 = seed;
            var see2 = seed;
            var see3 = seed;
            var see4 = seed;

            while (true) {
                seed = rapidMix(read64(p) ^ secret[0], read64(p + 8) ^ seed);
                see1 = rapidMix(read64(p + 16) ^ secret[1], read64(p + 24) ^ see1);
                see2 = rapidMix(read64(p + 32) ^ secret[2], read64(p + 40) ^ see2);
                see3 = rapidMix(read64(p + 48) ^ secret[3], read64(p + 56) ^ see3);
                see4 = rapidMix(read64(p + 64) ^ secret[4], read64(p + 72) ^ see4);
                p += 80;
                i -= 80;

                if (i <= 80) break;
            }

            seed ^= see1;
            see2 ^= see3;
            seed ^= see4;
            seed ^= see2;
        }

        if (i > 16) {
            seed = rapidMix(read64(p) ^ secret[2], read64(p + 8) ^ seed);

            if (i > 32) {
                seed = rapidMix(read64(p + 16) ^ secret[2], read64(p + 24) ^ seed);

                if (i > 48) {
                    seed = rapidMix(read64(p + 32) ^ secret[1], read64(p + 40) ^ seed);

                    if (i > 64) {
                        seed = rapidMix(read64(p + 48) ^ secret[1], read64(p + 56) ^ seed);
                    }
                }
            }
        }

        a = read64(p + i - 16) ^ i;
        b = read64(p + i - 8);
    }

    a ^= secret[1];
    b ^= seed;

    rapidMum(&a, &b);

    return rapidMix(a ^ secret[7], b ^ secret[1] ^ i);
}

pub fn rapidhashNanoInternal(key: []const u8, seed_in: u64, secret: *const [8]u64) u64 {
    var p: [*]const u8 = key.ptr;
    const len = key.len;
    var seed = seed_in ^ rapidMix(seed_in ^ secret[2], secret[1]);
    var a: u64 = 0;
    var b: u64 = 0;
    var i: usize = len;

    if (len <= 16) {
        if (len >= 4) {
            seed ^= len;

            if (len >= 8) {
                a = read64(p);
                b = read64(p + len - 8);
            } else {
                a = read32(p);
                b = read32(p + len - 4);
            }
        } else if (len > 0) {
            a = (@as(u64, p[0]) << 45) | p[len - 1];
            b = p[len >> 1];
        } else {
            a = 0;
            b = 0;
        }
    } else {
        if (i > 48) {
            var see1 = seed;
            var see2 = seed;

            while (true) {
                seed = rapidMix(read64(p) ^ secret[0], read64(p + 8) ^ seed);
                see1 = rapidMix(read64(p + 16) ^ secret[1], read64(p + 24) ^ see1);
                see2 = rapidMix(read64(p + 32) ^ secret[2], read64(p + 40) ^ see2);
                p += 48;
                i -= 48;

                if (i <= 48) break;
            }

            seed ^= see1;
            seed ^= see2;
        }

        if (i > 16) {
            seed = rapidMix(read64(p) ^ secret[2], read64(p + 8) ^ seed);

            if (i > 32) {
                seed = rapidMix(read64(p + 16) ^ secret[2], read64(p + 24) ^ seed);
            }
        }

        a = read64(p + i - 16) ^ i;
        b = read64(p + i - 8);
    }

    a ^= secret[1];
    b ^= seed;

    rapidMum(&a, &b);

    return rapidMix(a ^ secret[7], b ^ secret[1] ^ i);
}
