const std = @import("std");
const program = @import("program");
const allocation_testing = @import("allocation_testing");
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;
const seeded_test_seed: u64 = 0x123456789abcdef0;
const oracle_seed: u64 = 0x202612170330;
const oracle_path = "../../tmp/simd-toolchain-lab/oracle/rapidhash_oracle.txt";

const GoldenVector = struct {
    len: usize,
    rapidhash: u64,
    rapidhash_seed: u64,
    micro: u64,
    nano: u64,
};

const golden_vectors = [_]GoldenVector{
    .{ .len = 0, .rapidhash = 0x338dc4be2cecdae, .rapidhash_seed = 0x66db63b3916becf4, .micro = 0x338dc4be2cecdae, .nano = 0x338dc4be2cecdae },
    .{ .len = 1, .rapidhash = 0xc42d7635e33663c9, .rapidhash_seed = 0xd09512d0b095ba3a, .micro = 0xc42d7635e33663c9, .nano = 0xc42d7635e33663c9 },
    .{ .len = 2, .rapidhash = 0x32878002e18a9051, .rapidhash_seed = 0x96639d27a7c47d4e, .micro = 0x32878002e18a9051, .nano = 0x32878002e18a9051 },
    .{ .len = 3, .rapidhash = 0xa6e8c91049950c0a, .rapidhash_seed = 0x64a15a974426cbbd, .micro = 0xa6e8c91049950c0a, .nano = 0xa6e8c91049950c0a },
    .{ .len = 4, .rapidhash = 0x6e43a18363494783, .rapidhash_seed = 0x61d5c8a4220779b9, .micro = 0x6e43a18363494783, .nano = 0x6e43a18363494783 },
    .{ .len = 5, .rapidhash = 0x5994d04c031c53af, .rapidhash_seed = 0xa3bce4b0bc38af7f, .micro = 0x5994d04c031c53af, .nano = 0x5994d04c031c53af },
    .{ .len = 7, .rapidhash = 0x615b3a98db1d2388, .rapidhash_seed = 0x80bd75b4c201791a, .micro = 0x615b3a98db1d2388, .nano = 0x615b3a98db1d2388 },
    .{ .len = 8, .rapidhash = 0x5a09373afbfe7f1e, .rapidhash_seed = 0x254f5ebeca8e1c41, .micro = 0x5a09373afbfe7f1e, .nano = 0x5a09373afbfe7f1e },
    .{ .len = 15, .rapidhash = 0xadae417de385386a, .rapidhash_seed = 0x5d8a51fbb90567bd, .micro = 0xadae417de385386a, .nano = 0xadae417de385386a },
    .{ .len = 16, .rapidhash = 0xd53d07dba1111194, .rapidhash_seed = 0x8559000960801710, .micro = 0xd53d07dba1111194, .nano = 0xd53d07dba1111194 },
    .{ .len = 17, .rapidhash = 0xc4bf07880f030f25, .rapidhash_seed = 0x2065edf22184294c, .micro = 0xc4bf07880f030f25, .nano = 0xc4bf07880f030f25 },
    .{ .len = 32, .rapidhash = 0xa5191e04068289b5, .rapidhash_seed = 0xa9fb99d5fd31cd78, .micro = 0xa5191e04068289b5, .nano = 0xa5191e04068289b5 },
    .{ .len = 33, .rapidhash = 0x6e870f96f96bf3, .rapidhash_seed = 0xb306b598c095b141, .micro = 0x6e870f96f96bf3, .nano = 0x6e870f96f96bf3 },
    .{ .len = 47, .rapidhash = 0x571b0c3c51e2326b, .rapidhash_seed = 0xd879c613b3f5d7e5, .micro = 0x571b0c3c51e2326b, .nano = 0x571b0c3c51e2326b },
    .{ .len = 48, .rapidhash = 0xbb5d230d0c4084cb, .rapidhash_seed = 0xddbe27c3afcf7f07, .micro = 0xbb5d230d0c4084cb, .nano = 0xbb5d230d0c4084cb },
    .{ .len = 49, .rapidhash = 0x16c056281dddb8cf, .rapidhash_seed = 0xc90f14bd7b3d8b13, .micro = 0x16c056281dddb8cf, .nano = 0x9ce8f0e172854b13 },
    .{ .len = 63, .rapidhash = 0xd8906060e5ef4cc7, .rapidhash_seed = 0x70e867c03f11f791, .micro = 0xd8906060e5ef4cc7, .nano = 0x683f83d369a3e96f },
    .{ .len = 64, .rapidhash = 0x9f11a7f7563025a2, .rapidhash_seed = 0xf523290701ff61c6, .micro = 0x9f11a7f7563025a2, .nano = 0x1b7bf5615f2813a5 },
    .{ .len = 65, .rapidhash = 0xffcdd997e95b5cb7, .rapidhash_seed = 0xf673463e77ac4610, .micro = 0xffcdd997e95b5cb7, .nano = 0x339d61d6c53ef8e5 },
    .{ .len = 79, .rapidhash = 0x71e61a2d84b99462, .rapidhash_seed = 0x7a0c079b564cbe76, .micro = 0x71e61a2d84b99462, .nano = 0x1cd5bfd07efa3506 },
    .{ .len = 80, .rapidhash = 0x1d63410c10e73cca, .rapidhash_seed = 0x66c5dbaa87cc87c8, .micro = 0x1d63410c10e73cca, .nano = 0xd799781ccfb33737 },
    .{ .len = 81, .rapidhash = 0xcd41e5124ceb5221, .rapidhash_seed = 0x8a4f7ec122c3b805, .micro = 0xd1e797020834ad8a, .nano = 0xe53f2158f21a17bf },
    .{ .len = 95, .rapidhash = 0x9df8d26c2d9113ca, .rapidhash_seed = 0xfe3337a1ee3aa83a, .micro = 0xf7bb778eb05499a4, .nano = 0x9fabd810a648d450 },
    .{ .len = 96, .rapidhash = 0x84bd4452676b7167, .rapidhash_seed = 0x932a5bfa624d1a07, .micro = 0x5e207fefdf1c3b02, .nano = 0x18e7a7193d586722 },
    .{ .len = 97, .rapidhash = 0x4f587f4e4ad0ed98, .rapidhash_seed = 0xcbde5a822e70a74c, .micro = 0x7ab8c41b460481fd, .nano = 0x7a39b0914d5c6e8c },
    .{ .len = 111, .rapidhash = 0x2cfcd66413469eff, .rapidhash_seed = 0x4f297e795c4bbffe, .micro = 0xf712a83a1ec588c6, .nano = 0x729f857cb9a1abbb },
    .{ .len = 112, .rapidhash = 0xf1ee00b4ba5f8b8f, .rapidhash_seed = 0x463317726c260775, .micro = 0x10defdff9b58ac5, .nano = 0x991a1eaeacbc7c27 },
    .{ .len = 113, .rapidhash = 0xc0afcc7be4dd4e8b, .rapidhash_seed = 0x585390b0dd8d0508, .micro = 0x98ea3e238471bac9, .nano = 0x22a803b79f9679d5 },
    .{ .len = 127, .rapidhash = 0xc14af5222ca0db9e, .rapidhash_seed = 0x62f4ecbffd392712, .micro = 0x2b646432858730c7, .nano = 0x6124d4b120078c22 },
    .{ .len = 128, .rapidhash = 0x5ab27de63d477192, .rapidhash_seed = 0x69c9f6f5d2953859, .micro = 0xdae7aa12d311c265, .nano = 0xdb14f361d0315512 },
    .{ .len = 224, .rapidhash = 0xac05917f09f0e128, .rapidhash_seed = 0x88b50fce19b155b5, .micro = 0x9a4196270447e90a, .nano = 0xae38b9e56eb4b778 },
    .{ .len = 225, .rapidhash = 0x6bbc5eeb99f93c99, .rapidhash_seed = 0x6dd19208dade42af, .micro = 0x807496a590de0aff, .nano = 0x97d584d9e7273079 },
    .{ .len = 256, .rapidhash = 0xe2122e30f89d8fa0, .rapidhash_seed = 0x296152039f63f480, .micro = 0x6dd4bc44b06c8cbe, .nano = 0xb63fd0043770d959 },
    .{ .len = 1024, .rapidhash = 0x9dde26f70fd51bf9, .rapidhash_seed = 0x60faeea253a90903, .micro = 0xc254c03592626a42, .nano = 0x8cdc2e0a18f40010 },
    .{ .len = 65536, .rapidhash = 0xd15b1878ef0e8006, .rapidhash_seed = 0x49030955ae649825, .micro = 0x53bf252e6c8a2560, .nano = 0xc63d244b23ac049c },
};

fn splitmix64(state: *u64) u64 {
    state.* +%= 0x9e3779b97f4a7c15;
    var z = state.*;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;

    return z ^ (z >> 31);
}

fn fillOracleBuffer(buf: []u8) void {
    var rng: u64 = oracle_seed;
    var i: usize = 0;

    while (i < buf.len) : (i += 8) {
        std.mem.writeInt(u64, buf[i..][0..8], splitmix64(&rng), .little);
    }
}

fn run(arena: *Arena, op: []const u8, bytes: []const u8, seed: u64) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .bytes = bytes,
        .seed = seed,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn checkZeroAllocations(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const sample = "rapidhash-zero-allocation-sample-0123456789abcdef0123456789abcdef";

    for ([_][]const u8{ "rapidhash", "rapidhash_seed", "micro", "micro_seed", "nano", "nano_seed" }) |op| {
        _ = try run(&arena, op, sample, seeded_test_seed);
    }
}

test "std:hash performs zero heap allocations" {
    var arena = Arena.init(testing.failing_allocator);

    defer arena.deinit();

    var buf: [256]u8 = undefined;

    fillOracleBuffer(&buf);

    for ([_]usize{ 0, 17, 113, 256 }) |len| {
        const slice = buf[0..len];

        for ([_][]const u8{ "rapidhash", "rapidhash_seed", "micro", "micro_seed", "nano", "nano_seed" }) |op| {
            _ = try run(&arena, op, slice, seeded_test_seed);
        }
    }

    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkZeroAllocations, .{});
}

test "std:hash matches embedded golden vectors across all boundary lengths" {
    const buf = try testing.allocator.alloc(u8, 65536);

    defer testing.allocator.free(buf);

    fillOracleBuffer(buf);

    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    for (golden_vectors) |vec| {
        const slice = buf[0..vec.len];

        try testing.expectEqual(vec.rapidhash, try run(&arena, "rapidhash", slice, 0));
        try testing.expectEqual(vec.rapidhash_seed, try run(&arena, "rapidhash_seed", slice, seeded_test_seed));
        try testing.expectEqual(vec.micro, try run(&arena, "micro", slice, 0));
        try testing.expectEqual(vec.nano, try run(&arena, "nano", slice, 0));
    }
}

test "std:hash micro and nano seeded variants are deterministic and seed-sensitive" {
    const buf = try testing.allocator.alloc(u8, 1024);

    defer testing.allocator.free(buf);

    fillOracleBuffer(buf);

    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const alt_seed: u64 = 0xfedcba9876543210;

    for ([_]usize{ 0, 1, 16, 49, 81, 128, 1024 }) |len| {
        const slice = buf[0..len];
        const m0 = try run(&arena, "micro", slice, 0);
        const ms1 = try run(&arena, "micro_seed", slice, seeded_test_seed);
        const ms2 = try run(&arena, "micro_seed", slice, seeded_test_seed);
        const ms3 = try run(&arena, "micro_seed", slice, alt_seed);

        try testing.expectEqual(ms1, ms2);
        try testing.expect(ms1 != m0);
        try testing.expect(ms1 != ms3);

        const n0 = try run(&arena, "nano", slice, 0);
        const ns1 = try run(&arena, "nano_seed", slice, seeded_test_seed);
        const ns2 = try run(&arena, "nano_seed", slice, seeded_test_seed);
        const ns3 = try run(&arena, "nano_seed", slice, alt_seed);

        try testing.expectEqual(ns1, ns2);
        try testing.expect(ns1 != n0);
        try testing.expect(ns1 != ns3);
    }
}

test "std:hash bit-exact parity across full rapidhash_oracle.txt when present" {
    const data = std.Io.Dir.cwd().readFileAlloc(testing.io, oracle_path, testing.allocator, .limited(4 * 1024 * 1024)) catch |err| {
        if (err == error.FileNotFound) return;

        return err;
    };

    defer testing.allocator.free(data);

    const buf = try testing.allocator.alloc(u8, 65536);

    defer testing.allocator.free(buf);

    fillOracleBuffer(buf);

    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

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

        try testing.expectEqual(exp_h0, try run(&arena, "rapidhash", slice, 0));
        try testing.expectEqual(exp_h1, try run(&arena, "rapidhash_seed", slice, seeded_test_seed));
        try testing.expectEqual(exp_m0, try run(&arena, "micro", slice, 0));
        try testing.expectEqual(exp_n0, try run(&arena, "nano", slice, 0));

        count += 1;
    }

    try testing.expect(count >= 270);
}
