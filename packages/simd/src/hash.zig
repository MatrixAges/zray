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

pub const Variant = enum {
    full,
    micro,
    nano,
    fn chunkBytes(comptime self: Variant) usize {
        return switch (self) {
            .full => 112,
            .micro => 80,
            .nano => 48,
        };
    }
    fn lanes(comptime self: Variant) usize {
        return switch (self) {
            .full => 7,
            .micro => 5,
            .nano => 3,
        };
    }
};

const tail_secrets = [_]usize{ 2, 2, 1, 1, 2, 1 };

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
    return rapidhashVariant(.full, key, seed_in, &default_secret);
}

pub inline fn rapidhashMicro(key: []const u8) u64 {
    return rapidhashMicroWithSeed(key, 0);
}

pub inline fn rapidhashMicroWithSeed(key: []const u8, seed_in: u64) u64 {
    return rapidhashVariant(.micro, key, seed_in, &default_secret);
}

pub inline fn rapidhashNano(key: []const u8) u64 {
    return rapidhashNanoWithSeed(key, 0);
}

pub inline fn rapidhashNanoWithSeed(key: []const u8, seed_in: u64) u64 {
    return rapidhashVariant(.nano, key, seed_in, &default_secret);
}

pub fn rapidhashVariant(
    comptime variant: Variant,
    key: []const u8,
    seed_in: u64,
    secret: *const [8]u64,
) u64 {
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
        }
    } else {
        const chunk = comptime variant.chunkBytes();
        const lane_count = comptime variant.lanes();

        if (i > chunk) {
            var see: [lane_count - 1]u64 = @splat(seed);

            while (true) {
                seed = rapidMix(read64(p) ^ secret[0], read64(p + 8) ^ seed);

                inline for (1..lane_count) |lane| {
                    const offset = lane * 16;

                    see[lane - 1] = rapidMix(
                        read64(p + offset) ^ secret[lane],
                        read64(p + offset + 8) ^ see[lane - 1],
                    );
                }

                p += chunk;
                i -= chunk;

                if (i <= chunk) break;
            }

            inline for (see) |lane_seed| {
                seed ^= lane_seed;
            }
        }

        tail: {
            inline for (0..(lane_count - 1)) |step| {
                if (i <= (step + 1) * 16) break :tail;

                const offset = step * 16;

                seed = rapidMix(
                    read64(p + offset) ^ secret[tail_secrets[step]],
                    read64(p + offset + 8) ^ seed,
                );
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
