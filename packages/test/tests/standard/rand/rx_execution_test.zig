const std = @import("std");
const fmv_rx = @import("fmv_rx");
const rx_standard = @import("rx_standard");
const reference = @import("reference");
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;
const fmv_rx_source = @embedFile("fmv_rx_source");

const test_seeds = [_]u64{
    0,
    1,
    0xdeadbeefcafebabe,
    std.math.maxInt(u64),
};

fn runRx(arena: *Arena, seed: u64) !u64 {
    const raw = try fmv_rx.execute(arena, seed);

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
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

test "RX FMV dispatcher lowers to os.Dispatcher and returns exact tier-specialized results" {
    try testing.expect(hasFmvDispatcher(fmv_rx_source));

    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const tag = tierTag(rx_standard.os.simdTier());

    for (0..4) |_| {
        for (test_seeds) |seed| {
            _ = arena.reset(.retain_capacity);

            var ref_8 = reference.Xoshiro256PlusPlus8.init(seed);
            const exp = ref_8.nextVec()[0] ^ tag;
            const got_rx = try runRx(&arena, seed);

            try testing.expectEqual(exp, got_rx);
        }
    }

    try testing.expect(rx_standard.os.probeCallCount() == 1);
}
