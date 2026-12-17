const std = @import("std");
const builtin = @import("builtin");
const zsimd = @import("zsimd");

test "Xoshiro256++ 4x and 8x vector PRNG matches scalar lanes bit-for-bit" {
    const seed: u64 = 0x20261217cafe;
    var v4 = zsimd.prng.Xoshiro256PlusPlus4.init(seed);
    var v8 = zsimd.prng.Xoshiro256PlusPlus8.init(seed);
    var s4: [4]zsimd.prng.ScalarXoshiro256PlusPlus = undefined;
    var s8: [8]zsimd.prng.ScalarXoshiro256PlusPlus = undefined;

    for (0..4) |i| s4[i] = zsimd.prng.ScalarXoshiro256PlusPlus.init(seed +% @as(u64, i) *% 0x9e3779b97f4a7c15);
    for (0..8) |i| s8[i] = zsimd.prng.ScalarXoshiro256PlusPlus.init(seed +% @as(u64, i) *% 0x9e3779b97f4a7c15);

    for (0..64) |_| {
        const out4: [4]u64 = v4.nextVec();

        for (0..4) |i| try std.testing.expectEqual(s4[i].next(), out4[i]);

        const out8: [8]u64 = v8.nextVec();

        for (0..8) |i| try std.testing.expectEqual(s8[i].next(), out8[i]);
    }

    var fill_simd: [137]u8 = undefined;
    var fill_scal: [137]u8 = undefined;
    var p_simd = zsimd.prng.Xoshiro256PlusPlus8.init(99);
    var p_scal = zsimd.prng.Xoshiro256PlusPlusN(8, true).init(99);

    p_simd.fillBytes(&fill_simd);
    p_scal.fillBytes(&fill_scal);

    try std.testing.expectEqualSlices(u8, &fill_scal, &fill_simd);
}

fn selectDemoKernel(f: zsimd.cpu.Features) *const fn (u64) u64 {
    return switch (f.bestTier()) {
        .neon_aes, .neon, .avx512, .avx2, .sse42 => &struct {
            fn fast(x: u64) u64 {
                return x +% 1;
            }
        }.fast,
        .scalar => &struct {
            fn slow(x: u64) u64 {
                return x +% 1;
            }
        }.slow,
    };
}

test "Runtime CPU feature detection and FMV Dispatcher" {
    const f = zsimd.cpu.detectRuntime();

    if (builtin.cpu.arch == .aarch64) {
        try std.testing.expect(f.arch == .aarch64);
        try std.testing.expect(f.neon);
    } else if (builtin.cpu.arch == .x86_64) {
        try std.testing.expect(f.arch == .x86_64);
    }

    const tier = f.bestTier();

    try std.testing.expect(tier.name().len > 0);

    const DemoDispatch = zsimd.cpu.Dispatcher(*const fn (u64) u64, selectDemoKernel);

    try std.testing.expectEqual(@as(u64, 42), DemoDispatch.get()(41));
    try std.testing.expectEqual(@as(u64, 100), DemoDispatch.get()(99));
}
