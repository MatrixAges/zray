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

fn readOracleFile(allocator: std.mem.Allocator) !?[]u8 {
    const io = std.testing.io;

    const candidates = [_][]const u8{
        "../../tmp/simd-toolchain-lab/oracle/rapidhash_oracle.txt",
        "tmp/simd-toolchain-lab/oracle/rapidhash_oracle.txt",
    };

    for (candidates) |path| {
        const data = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024)) catch |err| {
            if (err == error.FileNotFound) continue;

            return err;
        };

        return data;
    }

    return null;
}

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
}

test "rapidhash_oracle.txt bit-exact parity across all lengths 0..65536" {
    const allocator = std.testing.allocator;
    const data = try readOracleFile(allocator) orelse return error.SkipZigTest;

    defer allocator.free(data);

    const buf = try allocator.alloc(u8, 65536);

    defer allocator.free(buf);
    fillDeterministicInput(buf);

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
