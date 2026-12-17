const std = @import("std");
const simd = @import("simd_ops.zig");

inline fn splitmix64(state: *u64) u64 {
    state.* +%= 0x9e3779b97f4a7c15;
    var z = state.*;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;

    return z ^ (z >> 31);
}

inline fn rotl64Scalar(x: u64, comptime k: u6) u64 {
    return (x << k) | (x >> @intCast(64 - @as(u7, k)));
}

pub const ScalarXoshiro256PlusPlus = struct {
    s: [4]u64,
    pub fn init(seed: u64) ScalarXoshiro256PlusPlus {
        var st = seed;

        return .{ .s = .{
            splitmix64(&st),
            splitmix64(&st),
            splitmix64(&st),
            splitmix64(&st),
        } };
    }
    pub inline fn next(self: *ScalarXoshiro256PlusPlus) u64 {
        const result = rotl64Scalar(self.s[0] +% self.s[3], 23) +% self.s[0];
        const t = self.s[1] << 17;
        self.s[2] ^= self.s[0];
        self.s[3] ^= self.s[1];
        self.s[1] ^= self.s[2];
        self.s[0] ^= self.s[3];
        self.s[2] ^= t;
        self.s[3] = rotl64Scalar(self.s[3], 45);

        return result;
    }
};

pub fn Xoshiro256PlusPlusN(comptime lanes: usize, comptime force_scalar: bool) type {
    // On 128-bit NEON / SSE, splitting >4 lanes into chunks of 4 (`2x @Vector(2, u64)`) prevents vector register spilling.
    if (lanes == 8 and !force_scalar) {
        return struct {
            const Half = Xoshiro256PlusPlusN(4, false);

            lo: Half,
            hi: Half,
            pub fn init(seed: u64) @This() {
                const lo = Half.init(seed);
                const hi = Half.init(seed +% @as(u64, 4) *% 0x9e3779b97f4a7c15);

                return .{ .lo = lo, .hi = hi };
            }
            pub inline fn nextVec(self: *@This()) @Vector(8, u64) {
                const a: [4]u64 = self.lo.nextVec();
                const b: [4]u64 = self.hi.nextVec();

                return a ++ b;
            }
            pub fn fillBytes(self: *@This(), dst: []u8) void {
                var pos: usize = 0;

                while (pos + 64 <= dst.len) : (pos += 64) {
                    const a: [32]u8 = @bitCast(self.lo.nextVec());
                    const b: [32]u8 = @bitCast(self.hi.nextVec());
                    dst[pos..][0..32].* = a;
                    dst[pos + 32 ..][0..32].* = b;
                }

                if (pos < dst.len) {
                    const v = self.nextVec();
                    const bytes: [64]u8 = @bitCast(v);

                    @memcpy(dst[pos..], bytes[0 .. dst.len - pos]);
                }
            }
        };
    }

    return struct {
        const V = @Vector(lanes, u64);
        const S = @Vector(lanes, u6);
        const use_simd = simd.llvmSimdEnabled(force_scalar);
        s0: V,
        s1: V,
        s2: V,
        s3: V,
        pub fn init(seed: u64) @This() {
            var s0_arr: [lanes]u64 = undefined;
            var s1_arr: [lanes]u64 = undefined;
            var s2_arr: [lanes]u64 = undefined;
            var s3_arr: [lanes]u64 = undefined;

            for (0..lanes) |lane| {
                const lane_seed = seed +% (@as(u64, lane) *% 0x9e3779b97f4a7c15);
                const scalar = ScalarXoshiro256PlusPlus.init(lane_seed);

                s0_arr[lane] = scalar.s[0];
                s1_arr[lane] = scalar.s[1];
                s2_arr[lane] = scalar.s[2];
                s3_arr[lane] = scalar.s[3];
            }

            return .{
                .s0 = s0_arr,
                .s1 = s1_arr,
                .s2 = s2_arr,
                .s3 = s3_arr,
            };
        }
        inline fn rotlVec(v: V, comptime k: u6) V {
            return (v << @as(S, @splat(k))) | (v >> @as(S, @splat(@intCast(64 - @as(u7, k)))));
        }
        pub inline fn nextVec(self: *@This()) V {
            if (comptime !use_simd) {
                var a0: [lanes]u64 = self.s0;
                var a1: [lanes]u64 = self.s1;
                var a2: [lanes]u64 = self.s2;
                var a3: [lanes]u64 = self.s3;
                var out: [lanes]u64 = undefined;

                for (0..lanes) |i| {
                    out[i] = rotl64Scalar(a0[i] +% a3[i], 23) +% a0[i];

                    const t = a1[i] << 17;
                    a2[i] ^= a0[i];
                    a3[i] ^= a1[i];
                    a1[i] ^= a2[i];
                    a0[i] ^= a3[i];
                    a2[i] ^= t;
                    a3[i] = rotl64Scalar(a3[i], 45);
                }

                self.s0 = a0;
                self.s1 = a1;
                self.s2 = a2;
                self.s3 = a3;

                return out;
            }

            const res = rotlVec(self.s0 +% self.s3, 23) +% self.s0;
            const t = self.s1 << @as(S, @splat(17));

            self.s2 ^= self.s0;
            self.s3 ^= self.s1;
            self.s1 ^= self.s2;
            self.s0 ^= self.s3;
            self.s2 ^= t;
            self.s3 = rotlVec(self.s3, 45);

            return res;
        }
        pub fn fillBytes(self: *@This(), dst: []u8) void {
            const stride = lanes * 8;
            var pos: usize = 0;

            while (pos + stride <= dst.len) : (pos += stride) {
                const v = self.nextVec();
                const bytes: [stride]u8 = @bitCast(v);
                dst[pos..][0..stride].* = bytes;
            }

            if (pos < dst.len) {
                const v = self.nextVec();
                const bytes: [stride]u8 = @bitCast(v);

                @memcpy(dst[pos..], bytes[0 .. dst.len - pos]);
            }
        }
    };
}

pub const Xoshiro256PlusPlus4 = Xoshiro256PlusPlusN(4, false);
pub const Xoshiro256PlusPlus8 = Xoshiro256PlusPlusN(8, false);
