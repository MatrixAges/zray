const std = @import("std");
const simd = @import("simd");
const seeded_test_key: u64 = 0x123456789abcdef0;

const Golden = struct {
    len: usize,
    h0: u64,
    h1: u64,
    m0: u64,
    n0: u64,
};

const golden_cases = [_]Golden{
    .{ .len = 0, .h0 = 0x338dc4be2cecdae, .h1 = 0x66db63b3916becf4, .m0 = 0x338dc4be2cecdae, .n0 = 0x338dc4be2cecdae },
    .{ .len = 1, .h0 = 0xc42d7635e33663c9, .h1 = 0xd09512d0b095ba3a, .m0 = 0xc42d7635e33663c9, .n0 = 0xc42d7635e33663c9 },
    .{ .len = 2, .h0 = 0x32878002e18a9051, .h1 = 0x96639d27a7c47d4e, .m0 = 0x32878002e18a9051, .n0 = 0x32878002e18a9051 },
    .{ .len = 3, .h0 = 0xa6e8c91049950c0a, .h1 = 0x64a15a974426cbbd, .m0 = 0xa6e8c91049950c0a, .n0 = 0xa6e8c91049950c0a },
    .{ .len = 4, .h0 = 0x6e43a18363494783, .h1 = 0x61d5c8a4220779b9, .m0 = 0x6e43a18363494783, .n0 = 0x6e43a18363494783 },
    .{ .len = 7, .h0 = 0x615b3a98db1d2388, .h1 = 0x80bd75b4c201791a, .m0 = 0x615b3a98db1d2388, .n0 = 0x615b3a98db1d2388 },
    .{ .len = 8, .h0 = 0x5a09373afbfe7f1e, .h1 = 0x254f5ebeca8e1c41, .m0 = 0x5a09373afbfe7f1e, .n0 = 0x5a09373afbfe7f1e },
    .{ .len = 15, .h0 = 0xadae417de385386a, .h1 = 0x5d8a51fbb90567bd, .m0 = 0xadae417de385386a, .n0 = 0xadae417de385386a },
    .{ .len = 16, .h0 = 0xd53d07dba1111194, .h1 = 0x8559000960801710, .m0 = 0xd53d07dba1111194, .n0 = 0xd53d07dba1111194 },
    .{ .len = 17, .h0 = 0xc4bf07880f030f25, .h1 = 0x2065edf22184294c, .m0 = 0xc4bf07880f030f25, .n0 = 0xc4bf07880f030f25 },
    .{ .len = 32, .h0 = 0xa5191e04068289b5, .h1 = 0xa9fb99d5fd31cd78, .m0 = 0xa5191e04068289b5, .n0 = 0xa5191e04068289b5 },
    .{ .len = 33, .h0 = 0x6e870f96f96bf3, .h1 = 0xb306b598c095b141, .m0 = 0x6e870f96f96bf3, .n0 = 0x6e870f96f96bf3 },
    .{ .len = 48, .h0 = 0xbb5d230d0c4084cb, .h1 = 0xddbe27c3afcf7f07, .m0 = 0xbb5d230d0c4084cb, .n0 = 0xbb5d230d0c4084cb },
    .{ .len = 49, .h0 = 0x16c056281dddb8cf, .h1 = 0xc90f14bd7b3d8b13, .m0 = 0x16c056281dddb8cf, .n0 = 0x9ce8f0e172854b13 },
    .{ .len = 64, .h0 = 0x9f11a7f7563025a2, .h1 = 0xf523290701ff61c6, .m0 = 0x9f11a7f7563025a2, .n0 = 0x1b7bf5615f2813a5 },
    .{ .len = 80, .h0 = 0x1d63410c10e73cca, .h1 = 0x66c5dbaa87cc87c8, .m0 = 0x1d63410c10e73cca, .n0 = 0xd799781ccfb33737 },
    .{ .len = 81, .h0 = 0xcd41e5124ceb5221, .h1 = 0x8a4f7ec122c3b805, .m0 = 0xd1e797020834ad8a, .n0 = 0xe53f2158f21a17bf },
    .{ .len = 112, .h0 = 0xf1ee00b4ba5f8b8f, .h1 = 0x463317726c260775, .m0 = 0x10defdff9b58ac5, .n0 = 0x991a1eaeacbc7c27 },
    .{ .len = 113, .h0 = 0xc0afcc7be4dd4e8b, .h1 = 0x585390b0dd8d0508, .m0 = 0x98ea3e238471bac9, .n0 = 0x22a803b79f9679d5 },
    .{ .len = 256, .h0 = 0xe2122e30f89d8fa0, .h1 = 0x296152039f63f480, .m0 = 0x6dd4bc44b06c8cbe, .n0 = 0xb63fd0043770d959 },
    .{ .len = 1024, .h0 = 0x9dde26f70fd51bf9, .h1 = 0x60faeea253a90903, .m0 = 0xc254c03592626a42, .n0 = 0x8cdc2e0a18f40010 },
    .{ .len = 65536, .h0 = 0xd15b1878ef0e8006, .h1 = 0x49030955ae649825, .m0 = 0x53bf252e6c8a2560, .n0 = 0xc63d244b23ac049c },
};

fn splitmix64(state: *u64) u64 {
    state.* +%= 0x9e3779b97f4a7c15;
    var z = state.*;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;

    return z ^ (z >> 31);
}

fn fillDeterministicInput(buf: []u8) void {
    var rng: u64 = 0x202612170330;
    var i: usize = 0;

    while (i < buf.len) : (i += 8) {
        const v = splitmix64(&rng);

        std.mem.writeInt(u64, buf[i..][0..8], v, .little);
    }
}

const short_prefixes = [_]struct { usize, u64, u64 }{
    .{ 5, 0x5994d04c031c53af, 0xa3bce4b0bc38af7f },
    .{ 6, 0x1fba835f66905f6e, 0x47e3608892f32d43 },
    .{ 9, 0x2eb53fd95bf061dc, 0xd2580737b216ff64 },
    .{ 10, 0xface2f0f32934b24, 0xb427c93fefd87251 },
    .{ 11, 0xb375a71fc2059927, 0xc0c48db3bf5515dd },
    .{ 12, 0x536fe6233acf95c8, 0xef77366bdb252f31 },
    .{ 13, 0xe574a1e2913fef5e, 0x5e3cd1bbcf50f1b9 },
    .{ 14, 0xf2b3f67ca9d53fb1, 0xe7b6b6c4ba9640c0 },
    .{ 18, 0x302b5d51c982e2be, 0x4e886aba5eacf2bf },
    .{ 19, 0x5d78af44afc4fa06, 0xfc0fa9c1acb2c4ff },
    .{ 20, 0x8a05804b4fc7684f, 0x1449e3a05a210aff },
    .{ 21, 0x19813d7ef238d6e4, 0x1e0e5ae2376285b5 },
    .{ 22, 0x0fea4ca0a66356e1, 0xbbfc33c2cffa5f35 },
    .{ 23, 0x81fe4c886314c5c1, 0x022bce2f38a11f1d },
    .{ 24, 0xb80191c19b4b367a, 0xc25ee2d44af45df4 },
    .{ 25, 0x2ada095d83299091, 0x8a23b187bcbc869d },
    .{ 26, 0x0683b0a93fbf3424, 0x6db205cd2b7d4258 },
    .{ 27, 0xa43f4ee854689b12, 0x92371a27c1b73d68 },
    .{ 28, 0xee6d9b4b76ae8421, 0xd37788c2e3a41725 },
    .{ 29, 0xde463a8b4d522311, 0x2c044d62cece769c },
    .{ 30, 0xed286c368588db14, 0xe7d95f96d2c0c90e },
    .{ 31, 0x3f2fc8ceac32fde9, 0xbcf321130ff66532 },
    .{ 34, 0x233265801073a489, 0x383adb76c012cbdd },
    .{ 35, 0x98cbca2f0e4a1686, 0x60f3d1f96e75bae0 },
    .{ 36, 0x02d5ec039da5d01c, 0xd2883eed0a72d163 },
    .{ 37, 0x0ed9a71f934bc56b, 0x363ab12c6f42111c },
    .{ 38, 0x847a41fccc487119, 0x8a4267f7742055f3 },
    .{ 39, 0x0b3da134e56790b2, 0x23c4dacc5d44f487 },
    .{ 40, 0x8c09e2ae3592d2ce, 0x91a3f5c0d04d613f },
    .{ 41, 0x1dc63fd8f5d76ea8, 0xa11385316a943530 },
    .{ 42, 0xb3b57d50402a780b, 0x966357d2719567c1 },
    .{ 43, 0xf1315e989f07bf81, 0xcfdf569db8376432 },
    .{ 44, 0xb4b26a44bc8f57b5, 0x6f50de30fd67e065 },
    .{ 45, 0x120047699c9cbdf7, 0x3f171b1f85bd1d8f },
    .{ 46, 0x13e0d3eabc3922a4, 0xabdbc68796dc11c3 },
    .{ 47, 0x571b0c3c51e2326b, 0xd879c613b3f5d7e5 },
    .{ 50, 0x5a6f8e1581d99ce6, 0xfbff27bb33e0e0a0 },
    .{ 51, 0x8d66be0cf204ab36, 0x041586fa4f7a9d73 },
    .{ 52, 0xfd69cbdde61e6379, 0xb4188d3f2aadc509 },
    .{ 53, 0x1bc81ee3084fa4da, 0x9a9369f721c3556d },
    .{ 54, 0x9fa9704ddb8cfcb9, 0xbfd582fce6e93a86 },
    .{ 55, 0x62f839b242cb70a2, 0xe48382505a6a154d },
    .{ 56, 0x519e7c72f2e5518a, 0xe7f620b8decae8d1 },
    .{ 57, 0x4f052b24a2ec5658, 0x18e98dd9d1b003c5 },
    .{ 58, 0xd8766e236331dcb4, 0x35f6e554776f81b6 },
    .{ 59, 0xfabf37927719b609, 0x85c0946bd53ce0c8 },
    .{ 60, 0x8afe47bcfd69710c, 0x2bc20822cb0e38c6 },
    .{ 61, 0x0a5e82836de75874, 0x332fd40f873de891 },
    .{ 62, 0x68576dd3433ae780, 0x8da0f64df75ff36d },
    .{ 63, 0xd8906060e5ef4cc7, 0x70e867c03f11f791 },
};

test "rapidhash golden parity across boundary lengths and seeded inputs" {
    const allocator = std.testing.allocator;
    const buf = try allocator.alloc(u8, 65536);

    defer allocator.free(buf);
    fillDeterministicInput(buf);

    for (golden_cases) |c| {
        const slice = buf[0..c.len];

        try std.testing.expectEqual(c.h0, simd.rapidhash(slice));
        try std.testing.expectEqual(c.h1, simd.rapidhashWithSeed(slice, seeded_test_key));
        try std.testing.expectEqual(c.m0, simd.rapidhashMicro(slice));
        try std.testing.expectEqual(c.n0, simd.rapidhashNano(slice));
    }

    try std.testing.expect(simd.rapidhashNanoWithSeed(buf[0..128], seeded_test_key) != simd.rapidhashNano(buf[0..128]));
    try std.testing.expect(simd.rapidhashMicroWithSeed(buf[0..128], seeded_test_key) != simd.rapidhashMicro(buf[0..128]));

    for (short_prefixes) |case| {
        const len, const plain, const seeded = case;
        const slice = buf[0..len];

        try std.testing.expectEqual(plain, simd.rapidhash(slice));
        try std.testing.expectEqual(seeded, simd.rapidhashWithSeed(slice, seeded_test_key));
    }

    const path = std.testing.environ.getAlloc(allocator, "ZXC_RAPIDHASH_ORACLE_FILE") catch |err| switch (err) {
        error.EnvironmentVariableMissing => return,
        else => return err,
    };

    defer allocator.free(path);

    const data = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, allocator, .limited(4 * 1024 * 1024));

    defer allocator.free(data);

    var lines = std.mem.splitScalar(u8, data, '\n');
    var count: usize = 0;

    while (lines.next()) |line| {
        if (line.len == 0) continue;

        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const len = try std.fmt.parseInt(usize, it.next().?, 10);
        const exp_h0 = try std.fmt.parseInt(u64, it.next().?, 16);
        const exp_h1 = try std.fmt.parseInt(u64, it.next().?, 16);
        const exp_m0 = try std.fmt.parseInt(u64, it.next().?, 16);
        const exp_n0 = try std.fmt.parseInt(u64, it.next().?, 16);
        const slice = buf[0..len];

        try std.testing.expectEqual(exp_h0, simd.rapidhash(slice));
        try std.testing.expectEqual(exp_h1, simd.rapidhashWithSeed(slice, seeded_test_key));
        try std.testing.expectEqual(exp_m0, simd.rapidhashMicro(slice));
        try std.testing.expectEqual(exp_n0, simd.rapidhashNano(slice));

        count += 1;
    }

    try std.testing.expect(count >= 260);
}
