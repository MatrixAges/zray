const builtin = @import("builtin");
const std = @import("std");
const program = @import("program");
const standard = @import("standard");
const reference = @import("reference");
const allocation_testing = @import("allocation_testing");
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;
const program_source = @embedFile("program_source");

const test_seeds = [_]u64{
    0,
    1,
    0xdeadbeefcafebabe,
    std.math.maxInt(u64),
};

const boundary_lengths = [_]usize{
    0,
    1,
    7,
    8,
    15,
    31,
    32,
    33,
    63,
    64,
    65,
    137,
    1024,
};

const Input = struct {
    seed: u64 = 0,
    count: u64 = 0,
    steps: u64 = 0,
    prefix: []const u8 = "",
    tier_idx: u64 = 0,
};

fn run(arena: *Arena, op: []const u8, in: Input) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .seed = in.seed,
        .count = in.count,
        .steps = in.steps,
        .prefix = in.prefix,
        .tier_idx = in.tier_idx,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn fillOracleScalar(rng: *reference.ScalarXoshiro256PlusPlus, dst: []u8) void {
    var pos: usize = 0;

    while (pos + 8 <= dst.len) : (pos += 8) {
        std.mem.writeInt(u64, dst[pos..][0..8], rng.next(), .little);
    }

    if (pos < dst.len) {
        var tmp: [8]u8 = undefined;

        std.mem.writeInt(u64, &tmp, rng.next(), .little);
        @memcpy(dst[pos..], tmp[0 .. dst.len - pos]);
    }
}

fn tierTag(tier: anytype) u64 {
    return switch (tier) {
        .Scalar => 0,
        .Neon => 1,
        .NeonAes => 2,
        .Sse42 => 3,
        .Avx2 => 4,
        .Avx512 => 5,
    };
}

fn hasFmvDispatcher(source: []const u8) bool {
    return std.mem.indexOf(u8, source, "@import(\"zxc_standard\")") != null and
        (std.mem.indexOf(u8, source, ".os).Dispatcher(") != null or
            std.mem.indexOf(u8, source, ".os.Dispatcher(") != null);
}

test "std:rand scalar, 4x, and 8x next steps match zsimd oracle for 64 steps" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    for (test_seeds) |seed| {
        var ref_s = reference.ScalarXoshiro256PlusPlus.init(seed);
        var ref_4 = reference.Xoshiro256PlusPlus4.init(seed);
        var ref_8 = reference.Xoshiro256PlusPlus8.init(seed);

        for (1..65) |step| {
            _ = arena.reset(.retain_capacity);

            const exp_s = ref_s.next();
            const got_s = try run(&arena, "scalar_step", .{ .seed = seed, .steps = step });

            try testing.expectEqual(exp_s, got_s.val);

            const exp_4: [4]u64 = ref_4.nextVec();
            const got_4 = try run(&arena, "x4_step", .{ .seed = seed, .steps = step });
            const lanes_4: [4]u64 = got_4.lanes4;

            try testing.expectEqualSlices(u64, &exp_4, &lanes_4);

            const exp_8: [8]u64 = ref_8.nextVec();
            const got_8 = try run(&arena, "x8_step", .{ .seed = seed, .steps = step });
            const lo_8: [4]u64 = got_8.lanes8_lo;
            const hi_8: [4]u64 = got_8.lanes8_hi;

            try testing.expectEqualSlices(u64, exp_8[0..4], &lo_8);
            try testing.expectEqualSlices(u64, exp_8[4..8], &hi_8);
        }
    }
}

test "std:rand fillBytes and appendBytes match zsimd oracle across boundary lengths and chained calls" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const prefix = "hdr:";
    const seed: u64 = 0xdeadbeefcafebabe;
    var oracle_buf: [1024]u8 = undefined;

    for (boundary_lengths) |len| {
        _ = arena.reset(.retain_capacity);
        const exp = oracle_buf[0..len];
        var ref_s = reference.ScalarXoshiro256PlusPlus.init(seed);

        fillOracleScalar(&ref_s, exp);

        const fill_s = try run(&arena, "scalar_fill", .{ .seed = seed, .count = len });
        const app_s = try run(&arena, "scalar_append", .{ .seed = seed, .count = len, .prefix = prefix });

        try testing.expectEqualSlices(u8, exp, fill_s.bytes);
        try testing.expectEqualStrings(prefix, app_s.bytes[0..prefix.len]);
        try testing.expectEqualSlices(u8, exp, app_s.bytes[prefix.len..]);

        var ref_4 = reference.Xoshiro256PlusPlus4.init(seed);

        ref_4.fillBytes(exp);

        const fill_4 = try run(&arena, "x4_fill", .{ .seed = seed, .count = len });
        const app_4 = try run(&arena, "x4_append", .{ .seed = seed, .count = len, .prefix = prefix });

        try testing.expectEqualSlices(u8, exp, fill_4.bytes);
        try testing.expectEqualStrings(prefix, app_4.bytes[0..prefix.len]);
        try testing.expectEqualSlices(u8, exp, app_4.bytes[prefix.len..]);

        var ref_8 = reference.Xoshiro256PlusPlus8.init(seed);

        ref_8.fillBytes(exp);

        const fill_8 = try run(&arena, "x8_fill", .{ .seed = seed, .count = len });
        const app_8 = try run(&arena, "x8_append", .{ .seed = seed, .count = len, .prefix = prefix });

        try testing.expectEqualSlices(u8, exp, fill_8.bytes);
        try testing.expectEqualStrings(prefix, app_8.bytes[0..prefix.len]);
        try testing.expectEqualSlices(u8, exp, app_8.bytes[prefix.len..]);
    }

    const ChainPair = struct { usize, usize };

    const chain_pairs = [_]ChainPair{
        .{ 0, 17 },
        .{ 1, 63 },
        .{ 7, 65 },
        .{ 31, 33 },
        .{ 64, 137 },
        .{ 137, 1024 },
    };

    var chain_buf1: [1024]u8 = undefined;
    var chain_buf2: [1024]u8 = undefined;

    for (chain_pairs) |pair| {
        const len1, const len2 = pair;

        _ = arena.reset(.retain_capacity);

        var ref_4 = reference.Xoshiro256PlusPlus4.init(seed);

        ref_4.fillBytes(chain_buf1[0..len1]);
        ref_4.fillBytes(chain_buf2[0..len2]);

        const fill_c4 = try run(&arena, "x4_fill_chain", .{ .seed = seed, .count = len1, .steps = len2 });
        const app_c4 = try run(&arena, "x4_append_chain", .{ .seed = seed, .count = len1, .steps = len2 });

        try testing.expectEqualSlices(u8, chain_buf2[0..len2], fill_c4.bytes);
        try testing.expectEqualSlices(u8, chain_buf1[0..len1], app_c4.bytes[0..len1]);
        try testing.expectEqualSlices(u8, chain_buf2[0..len2], app_c4.bytes[len1 .. len1 + len2]);

        var ref_8 = reference.Xoshiro256PlusPlus8.init(seed);

        ref_8.fillBytes(chain_buf1[0..len1]);
        ref_8.fillBytes(chain_buf2[0..len2]);

        const fill_c8 = try run(&arena, "x8_fill_chain", .{ .seed = seed, .count = len1, .steps = len2 });
        const app_c8 = try run(&arena, "x8_append_chain", .{ .seed = seed, .count = len1, .steps = len2 });

        try testing.expectEqualSlices(u8, chain_buf2[0..len2], fill_c8.bytes);
        try testing.expectEqualSlices(u8, chain_buf1[0..len1], app_c8.bytes[0..len1]);
        try testing.expectEqualSlices(u8, chain_buf2[0..len2], app_c8.bytes[len1 .. len1 + len2]);
    }
}

fn checkFillAllocations(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const seed: u64 = 0xdeadbeefcafebabe;
    const fs = try run(&arena, "scalar_fill", .{ .seed = seed, .count = 137 });
    const f4 = try run(&arena, "x4_fill", .{ .seed = seed, .count = 137 });
    const f8 = try run(&arena, "x8_fill", .{ .seed = seed, .count = 137 });

    try testing.expectEqual(@as(usize, 137), fs.bytes.len);
    try testing.expectEqual(@as(usize, 137), f4.bytes.len);
    try testing.expectEqual(@as(usize, 137), f8.bytes.len);
}

test "std:rand next steps allocate zero heap bytes, reused appendBytes allocates once, and fillBytes handles OOM" {
    var zero_arena = Arena.init(testing.failing_allocator);

    defer zero_arena.deinit();

    for (test_seeds) |seed| {
        _ = try run(&zero_arena, "scalar_step", .{ .seed = seed, .steps = 16 });
        _ = try run(&zero_arena, "x4_step", .{ .seed = seed, .steps = 16 });
        _ = try run(&zero_arena, "x8_step", .{ .seed = seed, .steps = 16 });
    }

    const reuse_steps: usize = 8;
    const reuse_count: usize = 8192;
    const seed: u64 = 0xdeadbeefcafebabe;

    {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{
            .fail_index = 1,
            .resize_fail_index = 0,
        });

        var arena = Arena.init(failing.allocator());

        defer arena.deinit();

        const out4 = try run(&arena, "x4_reuse", .{ .seed = seed, .count = reuse_count, .steps = reuse_steps });

        try testing.expectEqual(@as(usize, 1), failing.allocations);

        var ref_4 = reference.Xoshiro256PlusPlus4.init(seed);
        var exp4: [reuse_count]u8 = undefined;

        for (0..reuse_steps) |_| ref_4.fillBytes(&exp4);
        try testing.expectEqualSlices(u8, &exp4, out4.bytes);
    }

    {
        var failing = std.testing.FailingAllocator.init(testing.allocator, .{
            .fail_index = 1,
            .resize_fail_index = 0,
        });

        var arena = Arena.init(failing.allocator());

        defer arena.deinit();

        const out8 = try run(&arena, "x8_reuse", .{ .seed = seed, .count = reuse_count, .steps = reuse_steps });

        try testing.expectEqual(@as(usize, 1), failing.allocations);

        var ref_8 = reference.Xoshiro256PlusPlus8.init(seed);
        var exp8: [reuse_count]u8 = undefined;

        for (0..reuse_steps) |_| ref_8.fillBytes(&exp8);
        try testing.expectEqualSlices(u8, &exp8, out8.bytes);
    }

    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkFillAllocations, .{});
}

test "std:os runtime CPU detection probes once and agrees with host architecture" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const first = try run(&arena, "os_info", .{});

    try testing.expect(first.tier == first.cpu.tier);
    try testing.expect(first.tier_name.len > 0);

    switch (builtin.cpu.arch) {
        .aarch64 => {
            try testing.expect(first.cpu.arch == .Aarch64);
            try testing.expect(first.cpu.neon);
            try testing.expect(first.tier == .Neon or first.tier == .NeonAes);
        },
        .x86_64 => {
            try testing.expect(first.cpu.arch == .X86_64);
        },
        else => {},
    }

    for (0..6) |idx| {
        const named = try run(&arena, "tier_name", .{ .tier_idx = idx });

        try testing.expect(named.tier_name.len > 0);
    }

    for (0..5) |_| {
        const again = try run(&arena, "os_info", .{});

        try testing.expectEqual(first.tier, again.tier);
        try testing.expectEqualStrings(first.tier_name, again.tier_name);
    }

    try testing.expect(standard.os.probeCallCount() == 1);
}

test "FMV dispatcher lowers to os.Dispatcher and returns exact tier-specialized results" {
    try testing.expect(hasFmvDispatcher(program_source));

    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const info = try run(&arena, "os_info", .{});
    const tag = tierTag(info.tier);

    for (0..4) |_| {
        for (test_seeds) |seed| {
            _ = arena.reset(.retain_capacity);

            var ref_8 = reference.Xoshiro256PlusPlus8.init(seed);
            const exp = ref_8.nextVec()[0] ^ tag;
            const got_zx = (try run(&arena, "fmv_zx", .{ .seed = seed })).fmv_val;

            try testing.expectEqual(exp, got_zx);
        }
    }

    try testing.expect(standard.os.probeCallCount() == 1);
}
