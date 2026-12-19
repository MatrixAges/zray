const std = @import("std");
const roaring = @import("zsimd").roaring;

fn initRoaring() roaring.RoaringBitmap {
    if (@hasDecl(roaring.RoaringBitmap, "empty")) return roaring.RoaringBitmap.empty;

    return .{};
}

fn initScalar() roaring.ScalarBitSet {
    if (@hasDecl(roaring.ScalarBitSet, "empty")) return roaring.ScalarBitSet.empty;

    return .{};
}

fn callMut(res: anytype) !void {
    const T = @TypeOf(res);

    switch (@typeInfo(T)) {
        .error_union => |eu| {
            if (eu.payload == void) {
                try res;
            } else {
                _ = try res;
            }
        },
        .void => {},
        else => {},
    }
}

fn roaringEquals(a: *const roaring.RoaringBitmap, b: *const roaring.RoaringBitmap) bool {
    return a.equals(b);
}

fn addBoth(allocator: std.mem.Allocator, r: *roaring.RoaringBitmap, s: *roaring.ScalarBitSet, value: u32) !void {
    try callMut(r.add(allocator, value));
    try callMut(s.add(allocator, value));
}

fn addRangeBoth(allocator: std.mem.Allocator, r: *roaring.RoaringBitmap, s: *roaring.ScalarBitSet, min: u32, max_exclusive: u32) !void {
    try callMut(r.addRange(allocator, min, max_exclusive));
    try callMut(s.addRange(allocator, min, max_exclusive));
}

fn addRangeClosedBoth(allocator: std.mem.Allocator, r: *roaring.RoaringBitmap, s: *roaring.ScalarBitSet, min: u32, max_inclusive: u32) !void {
    try callMut(r.addRangeClosed(allocator, min, max_inclusive));
    try callMut(s.addRangeClosed(allocator, min, max_inclusive));
}

fn removeBoth(allocator: std.mem.Allocator, r: *roaring.RoaringBitmap, s: *roaring.ScalarBitSet, value: u32) !void {
    try callMut(r.remove(allocator, value));
    try callMut(s.remove(value));
}

fn removeRangeBoth(allocator: std.mem.Allocator, r: *roaring.RoaringBitmap, s: *roaring.ScalarBitSet, min: u32, max_exclusive: u32) !void {
    try callMut(r.removeRange(allocator, min, max_exclusive));
    try callMut(s.removeRange(min, max_exclusive));
}

fn assertParity(allocator: std.mem.Allocator, r: *const roaring.RoaringBitmap, s: *const roaring.ScalarBitSet) !void {
    const r_card: u64 = @intCast(r.cardinality());
    const s_card: u64 = @intCast(s.cardinality());

    try std.testing.expectEqual(s_card, r_card);
    try std.testing.expectEqual(s_card == 0, r.isEmpty());
    try std.testing.expectEqual(s_card, @as(u64, @intCast(r.stats().cardinality)));

    const r_arr = try r.toArray(allocator);

    defer allocator.free(r_arr);

    const s_arr = try s.toArray(allocator);

    defer allocator.free(s_arr);

    try std.testing.expectEqual(s_card, @as(u64, @intCast(s_arr.len)));
    try std.testing.expectEqualSlices(u32, s_arr, r_arr);
    try std.testing.expectEqual(s.contains(0), r.contains(0));
    try std.testing.expectEqual(@as(u64, @intCast(s.rank(0))), @as(u64, @intCast(r.rank(0))));
    try std.testing.expectEqual(s.contains(0xFFFF_FFFF), r.contains(0xFFFF_FFFF));
    try std.testing.expectEqual(@as(u64, @intCast(s.rank(0xFFFF_FFFF))), @as(u64, @intCast(r.rank(0xFFFF_FFFF))));
    try std.testing.expectEqual(@as(?u32, null), r.select(@intCast(r_arr.len)));
    try std.testing.expectEqual(@as(?u32, null), s.select(@intCast(s_arr.len)));

    if (s_arr.len > 0) {
        const sample_indices = [_]usize{
            0,
            s_arr.len / 4,
            s_arr.len / 2,
            (s_arr.len * 3) / 4,
            s_arr.len - 1,
        };

        for (sample_indices) |idx| {
            const v = s_arr[idx];

            try std.testing.expectEqual(@as(?u32, v), r.select(@intCast(idx)));
            try std.testing.expectEqual(@as(?u32, v), s.select(@intCast(idx)));
            try std.testing.expect(r.contains(v));
            try std.testing.expect(s.contains(v));
            try std.testing.expectEqual(@as(u64, @intCast(s.rank(v))), @as(u64, @intCast(r.rank(v))));

            if (v > 0) {
                try std.testing.expectEqual(s.contains(v - 1), r.contains(v - 1));
                try std.testing.expectEqual(@as(u64, @intCast(s.rank(v - 1))), @as(u64, @intCast(r.rank(v - 1))));
            }

            if (v < std.math.maxInt(u32)) {
                try std.testing.expectEqual(s.contains(v + 1), r.contains(v + 1));
                try std.testing.expectEqual(@as(u64, @intCast(s.rank(v + 1))), @as(u64, @intCast(r.rank(v + 1))));
            }
        }
    }
}

fn checkPairOps(
    allocator: std.mem.Allocator,
    r_a: *const roaring.RoaringBitmap,
    s_a: *const roaring.ScalarBitSet,
    r_b: *const roaring.RoaringBitmap,
    s_b: *const roaring.ScalarBitSet,
) !void {
    try std.testing.expectEqual(s_a.equals(s_b), roaringEquals(r_a, r_b));
    try std.testing.expectEqual(s_b.equals(s_a), roaringEquals(r_b, r_a));

    var r_union = try roaring.RoaringBitmap.unionOf(allocator, r_a, r_b);

    defer r_union.deinit(allocator);

    var s_union = try roaring.ScalarBitSet.unionOf(allocator, s_a, s_b);

    defer s_union.deinit(allocator);

    try assertParity(allocator, &r_union, &s_union);

    {
        var r_in = try r_a.clone(allocator);

        defer r_in.deinit(allocator);

        try callMut(r_in.unionWith(allocator, r_b));
        try std.testing.expect(roaringEquals(&r_in, &r_union));
        try assertParity(allocator, &r_in, &s_union);
    }

    var r_inter = try roaring.RoaringBitmap.intersectOf(allocator, r_a, r_b);

    defer r_inter.deinit(allocator);

    var s_inter = try roaring.ScalarBitSet.intersectOf(allocator, s_a, s_b);

    defer s_inter.deinit(allocator);

    try assertParity(allocator, &r_inter, &s_inter);

    {
        var r_in = try r_a.clone(allocator);

        defer r_in.deinit(allocator);

        try callMut(r_in.intersectWith(allocator, r_b));
        try std.testing.expect(roaringEquals(&r_in, &r_inter));
        try assertParity(allocator, &r_in, &s_inter);
    }

    var r_diff = try roaring.RoaringBitmap.differenceOf(allocator, r_a, r_b);

    defer r_diff.deinit(allocator);

    var s_diff = try roaring.ScalarBitSet.differenceOf(allocator, s_a, s_b);

    defer s_diff.deinit(allocator);

    try assertParity(allocator, &r_diff, &s_diff);

    {
        var r_in = try r_a.clone(allocator);

        defer r_in.deinit(allocator);

        try callMut(r_in.differenceWith(allocator, r_b));
        try std.testing.expect(roaringEquals(&r_in, &r_diff));
        try assertParity(allocator, &r_in, &s_diff);
    }

    var r_xor = try roaring.RoaringBitmap.xorOf(allocator, r_a, r_b);

    defer r_xor.deinit(allocator);

    var s_xor = try roaring.ScalarBitSet.xorOf(allocator, s_a, s_b);

    defer s_xor.deinit(allocator);

    try assertParity(allocator, &r_xor, &s_xor);

    {
        var r_in = try r_a.clone(allocator);

        defer r_in.deinit(allocator);

        try callMut(r_in.xorWith(allocator, r_b));
        try std.testing.expect(roaringEquals(&r_in, &r_xor));
        try assertParity(allocator, &r_in, &s_xor);
    }

    const r_and_card = roaring.RoaringBitmap.andCardinality(r_a, r_b);
    const s_and_card: u64 = @intCast(roaring.ScalarBitSet.andCardinality(s_a, s_b));

    try std.testing.expectEqual(s_and_card, r_and_card);
    try std.testing.expectEqual(@as(u64, @intCast(r_inter.cardinality())), r_and_card);

    const r_or_card = roaring.RoaringBitmap.orCardinality(r_a, r_b);
    const s_or_card: u64 = @intCast(roaring.ScalarBitSet.orCardinality(s_a, s_b));

    try std.testing.expectEqual(s_or_card, r_or_card);
    try std.testing.expectEqual(@as(u64, @intCast(r_union.cardinality())), r_or_card);
}

fn assertExhaustiveRankSelect(allocator: std.mem.Allocator, r: *const roaring.RoaringBitmap, s: *const roaring.ScalarBitSet) !void {
    const arr = try s.toArray(allocator);

    defer allocator.free(arr);

    for (arr, 0..) |v, idx| {
        try std.testing.expectEqual(@as(?u32, v), r.select(@intCast(idx)));
        try std.testing.expectEqual(@as(u64, @intCast(s.rank(v))), @as(u64, @intCast(r.rank(v))));

        if (v > 0) {
            try std.testing.expectEqual(s.contains(v - 1), r.contains(v - 1));
            try std.testing.expectEqual(@as(u64, @intCast(s.rank(v - 1))), @as(u64, @intCast(r.rank(v - 1))));
        }
    }
}

test "roaring exhaustive 3x3 container matrix across array, bitmap, and run" {
    const allocator = std.testing.allocator;
    var r_arr = initRoaring();

    defer r_arr.deinit(allocator);

    var s_arr = initScalar();

    defer s_arr.deinit(allocator);

    var r_bmp = initRoaring();

    defer r_bmp.deinit(allocator);

    var s_bmp = initScalar();

    defer s_bmp.deinit(allocator);

    var r_run = initRoaring();

    defer r_run.deinit(allocator);

    var s_run = initScalar();

    defer s_run.deinit(allocator);

    const keys = [_]u16{ 0, 2 };

    for (keys) |k| {
        const base: u32 = @as(u32, k) << 16;
        // 1. Sparse array (~300 elements per chunk)
        var arr_vals: [300]u32 = undefined;

        for (0..300) |i| {
            const v = base + @as(u32, @intCast(i * 197 + 13));

            arr_vals[i] = v;

            try callMut(s_arr.add(allocator, v));
        }

        try callMut(r_arr.addMany(allocator, &arr_vals));

        // 2. Dense strided bitmap (~5000 elements per chunk, > 4096 and non-run-compressible)
        for (0..5000) |i| {
            const v = base + @as(u32, @intCast(i * 10 + (if (k == 2) @as(usize, 5) else 0)));

            try addBoth(allocator, &r_bmp, &s_bmp, v);
        }

        // 3. Contiguous runs converted via runOptimize
        try addRangeBoth(allocator, &r_run, &s_run, base + 100, base + 5000);
        try addRangeBoth(allocator, &r_run, &s_run, base + 10000, base + 15000);
        try addRangeBoth(allocator, &r_run, &s_run, base + 20000, base + 20500);
        try addRangeBoth(allocator, &r_run, &s_run, base + 40000, base + 42000);
    }

    try std.testing.expect(try r_run.runOptimize(allocator));
    try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_arr.containerKindForKey(0));
    try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_arr.containerKindForKey(2));
    try std.testing.expectEqual(@as(?roaring.ContainerKind, null), r_arr.containerKindForKey(1));
    try std.testing.expectEqual(@as(?roaring.ContainerKind, .bitmap), r_bmp.containerKindForKey(0));
    try std.testing.expectEqual(@as(?roaring.ContainerKind, .bitmap), r_bmp.containerKindForKey(2));
    try std.testing.expectEqual(@as(?roaring.ContainerKind, .run), r_run.containerKindForKey(0));
    try std.testing.expectEqual(@as(?roaring.ContainerKind, .run), r_run.containerKindForKey(2));

    // Cross-container equality: .run vs uncompressed .bitmap and .run vs uncompressed .array
    {
        var r_run_uncompressed = try r_run.clone(allocator);

        defer r_run_uncompressed.deinit(allocator);

        try std.testing.expect(try r_run_uncompressed.removeRunCompression(allocator));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .bitmap), r_run_uncompressed.containerKindForKey(0));
        try std.testing.expect(roaringEquals(&r_run, &r_run_uncompressed));
        try std.testing.expect(roaringEquals(&r_run_uncompressed, &r_run));

        var r_small_arr = initRoaring();

        defer r_small_arr.deinit(allocator);

        try callMut(r_small_arr.addRange(allocator, 1000, 1120));

        var r_small_run = try r_small_arr.clone(allocator);

        defer r_small_run.deinit(allocator);

        try std.testing.expect(try r_small_run.runOptimize(allocator));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_small_arr.containerKindForKey(0));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .run), r_small_run.containerKindForKey(0));
        try std.testing.expect(roaringEquals(&r_small_arr, &r_small_run));
        try std.testing.expect(roaringEquals(&r_small_run, &r_small_arr));
    }

    try assertParity(allocator, &r_arr, &s_arr);
    try assertParity(allocator, &r_bmp, &s_bmp);
    try assertParity(allocator, &r_run, &s_run);
    try assertExhaustiveRankSelect(allocator, &r_arr, &s_arr);
    try assertExhaustiveRankSelect(allocator, &r_bmp, &s_bmp);
    try assertExhaustiveRankSelect(allocator, &r_run, &s_run);

    const r_sets = [_]*const roaring.RoaringBitmap{ &r_arr, &r_bmp, &r_run };
    const s_sets = [_]*const roaring.ScalarBitSet{ &s_arr, &s_bmp, &s_run };

    for (r_sets, s_sets) |ra, sa| {
        for (r_sets, s_sets) |rb, sb| {
            try checkPairOps(allocator, ra, sa, rb, sb);
        }
    }
}

test "roaring boundary cases, 4096<->4097 transitions, and run invariants" {
    const allocator = std.testing.allocator;

    // 1. Empty bitmap invariants
    {
        var r_empty = initRoaring();

        defer r_empty.deinit(allocator);

        var s_empty = initScalar();

        defer s_empty.deinit(allocator);

        try std.testing.expect(r_empty.isEmpty());
        try std.testing.expectEqual(@as(u64, 0), @as(u64, @intCast(r_empty.cardinality())));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, null), r_empty.containerKindForKey(0));

        const st = r_empty.stats();

        try std.testing.expectEqual(@as(usize, 0), st.array_containers);
        try std.testing.expectEqual(@as(usize, 0), st.bitmap_containers);
        try std.testing.expectEqual(@as(usize, 0), st.run_containers);
        try std.testing.expectEqual(@as(u64, 0), @as(u64, @intCast(st.cardinality)));
        try assertParity(allocator, &r_empty, &s_empty);
        try checkPairOps(allocator, &r_empty, &s_empty, &r_empty, &s_empty);
        // No-op ranges on empty
        try addRangeBoth(allocator, &r_empty, &s_empty, 100, 100);
        try addRangeBoth(allocator, &r_empty, &s_empty, 200, 100);
        try removeRangeBoth(allocator, &r_empty, &s_empty, 100, 100);
        try removeRangeBoth(allocator, &r_empty, &s_empty, 200, 100);
        try std.testing.expect(r_empty.isEmpty());
        // 0 and 0xFFFF_FFFF endpoints
        try addBoth(allocator, &r_empty, &s_empty, 0);
        try addBoth(allocator, &r_empty, &s_empty, 0xFFFF_FFFF);
        try addBoth(allocator, &r_empty, &s_empty, 0xFFFF_FFFE);
        try addBoth(allocator, &r_empty, &s_empty, 65535);
        try addBoth(allocator, &r_empty, &s_empty, 65536);
        try assertParity(allocator, &r_empty, &s_empty);
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_empty.containerKindForKey(0));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_empty.containerKindForKey(1));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_empty.containerKindForKey(0xFFFF));
        try addRangeClosedBoth(allocator, &r_empty, &s_empty, 0xFFFF_FFF0, 0xFFFF_FFFF);
        try removeRangeBoth(allocator, &r_empty, &s_empty, 0xFFFF_FFF4, 0xFFFF_FFFF);
        try std.testing.expect(r_empty.contains(0xFFFF_FFFF));
        try removeBoth(allocator, &r_empty, &s_empty, 0xFFFF_FFFF);
        try assertParity(allocator, &r_empty, &s_empty);

        r_empty.clearRetainingCapacity(allocator);
        s_empty.clearRetainingCapacity();

        try assertParity(allocator, &r_empty, &s_empty);
        try addBoth(allocator, &r_empty, &s_empty, 42);
        try assertParity(allocator, &r_empty, &s_empty);
    }
    // 2. Full single chunk via addRangeClosed(0, 65535)
    {
        var r_full = initRoaring();

        defer r_full.deinit(allocator);

        var s_full = initScalar();

        defer s_full.deinit(allocator);

        try addRangeClosedBoth(allocator, &r_full, &s_full, 0, 65535);
        try std.testing.expect(try r_full.runOptimize(allocator));

        const full_stats = r_full.stats();

        try std.testing.expect(try r_full.runOptimize(allocator));
        try std.testing.expectEqual(full_stats, r_full.stats());
        try std.testing.expectEqual(@as(u64, 65536), @as(u64, @intCast(r_full.cardinality())));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .run), r_full.containerKindForKey(0));
        try std.testing.expectEqual(@as(usize, 1), r_full.stats().run_containers);
        try std.testing.expectEqual(@as(u64, 65536), @as(u64, @intCast(r_full.rank(65535))));
        try std.testing.expectEqual(@as(u64, 65536), @as(u64, @intCast(r_full.rank(65536))));
        try std.testing.expectEqual(@as(?u32, 0), r_full.select(0));
        try std.testing.expectEqual(@as(?u32, 65535), r_full.select(65535));
        try std.testing.expectEqual(@as(?u32, null), r_full.select(65536));
        try assertParity(allocator, &r_full, &s_full);
    }
    // 3. Exact 4096 <-> 4097 Array <-> Bitmap promote/demote boundary (add/remove & set ops)
    {
        var r = initRoaring();

        defer r.deinit(allocator);

        var s = initScalar();

        defer s.deinit(allocator);

        for (0..roaring.ARRAY_MAX_CARDINALITY) |i| {
            try addBoth(allocator, &r, &s, @intCast(i * 2));
        }

        try std.testing.expectEqual(@as(u64, 4096), @as(u64, @intCast(r.cardinality())));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r.containerKindForKey(0));
        try assertParity(allocator, &r, &s);

        const extra_val: u32 = @intCast(roaring.ARRAY_MAX_CARDINALITY * 2);

        try addBoth(allocator, &r, &s, extra_val);
        try std.testing.expectEqual(@as(u64, 4097), @as(u64, @intCast(r.cardinality())));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .bitmap), r.containerKindForKey(0));
        try assertParity(allocator, &r, &s);
        try removeBoth(allocator, &r, &s, extra_val);
        try std.testing.expectEqual(@as(u64, 4096), @as(u64, @intCast(r.cardinality())));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r.containerKindForKey(0));
        try assertParity(allocator, &r, &s);

        var r_single = initRoaring();

        defer r_single.deinit(allocator);

        var s_single = initScalar();

        defer s_single.deinit(allocator);

        try addBoth(allocator, &r_single, &s_single, extra_val);

        var r_4097 = try roaring.RoaringBitmap.unionOf(allocator, &r, &r_single);

        defer r_4097.deinit(allocator);

        var s_4097 = try roaring.ScalarBitSet.unionOf(allocator, &s, &s_single);

        defer s_4097.deinit(allocator);

        try std.testing.expectEqual(@as(?roaring.ContainerKind, .bitmap), r_4097.containerKindForKey(0));
        try assertParity(allocator, &r_4097, &s_4097);

        var r_diff = try roaring.RoaringBitmap.differenceOf(allocator, &r_4097, &r_single);

        defer r_diff.deinit(allocator);

        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_diff.containerKindForKey(0));
        try assertParity(allocator, &r_diff, &s);

        var r_inter = try roaring.RoaringBitmap.intersectOf(allocator, &r_4097, &r);

        defer r_inter.deinit(allocator);

        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_inter.containerKindForKey(0));
        try assertParity(allocator, &r_inter, &s);

        var r_xor = try roaring.RoaringBitmap.xorOf(allocator, &r_4097, &r_single);

        defer r_xor.deinit(allocator);

        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_xor.containerKindForKey(0));
        try assertParity(allocator, &r_xor, &s);

        // In-place demotion via intersectWith / differenceWith
        var r_in = try r_4097.clone(allocator);

        defer r_in.deinit(allocator);

        try callMut(r_in.differenceWith(allocator, &r_single));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_in.containerKindForKey(0));
        try assertParity(allocator, &r_in, &s);
    }

    // 4. Adjacent run merging, middle run split, idempotence, and removeRunCompression round-trip
    {
        var r = initRoaring();

        defer r.deinit(allocator);

        var s = initScalar();

        defer s.deinit(allocator);

        try addRangeBoth(allocator, &r, &s, 10, 21);
        try addRangeBoth(allocator, &r, &s, 21, 31);
        try addRangeBoth(allocator, &r, &s, 31, 50);
        try std.testing.expect(try r.runOptimize(allocator));

        const adj_stats = r.stats();

        try std.testing.expect(try r.runOptimize(allocator));
        try std.testing.expectEqual(adj_stats, r.stats());
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .run), r.containerKindForKey(0));
        try assertParity(allocator, &r, &s);

        // Split middle run by removing single point and sub-range
        try removeBoth(allocator, &r, &s, 25);
        try removeRangeBoth(allocator, &r, &s, 32, 38);
        try addBoth(allocator, &r, &s, 25);
        try assertParity(allocator, &r, &s);

        // Sparse array stays array under runOptimize
        var r_sparse = initRoaring();

        defer r_sparse.deinit(allocator);

        for (0..300) |i| {
            try callMut(r_sparse.add(allocator, @intCast(i * 10)));
        }

        try std.testing.expect(!try r_sparse.runOptimize(allocator));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r_sparse.containerKindForKey(0));
        // removeRunCompression round-trip for both small (<=4096 -> array) and large (>4096 -> bitmap)
        try std.testing.expect(try r.removeRunCompression(allocator));
        try std.testing.expect(!try r.removeRunCompression(allocator));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .array), r.containerKindForKey(0));
        try assertParity(allocator, &r, &s);

        var r_big = initRoaring();

        defer r_big.deinit(allocator);

        var s_big = initScalar();

        defer s_big.deinit(allocator);

        try addRangeBoth(allocator, &r_big, &s_big, 1000, 11000);
        try std.testing.expect(try r_big.runOptimize(allocator));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .run), r_big.containerKindForKey(0));
        try std.testing.expect(try r_big.removeRunCompression(allocator));
        try std.testing.expectEqual(@as(?roaring.ContainerKind, .bitmap), r_big.containerKindForKey(0));
        try assertParity(allocator, &r_big, &s_big);
    }
}

fn populateRandomSet(
    allocator: std.mem.Allocator,
    rand: std.Random,
    r: *roaring.RoaringBitmap,
    s: *roaring.ScalarBitSet,
    max_keys: u32,
) !void {
    const ops = rand.intRangeAtMost(usize, 0, 28);

    for (0..ops) |_| {
        const key = rand.uintLessThan(u32, max_keys);
        const base = key << 16;
        const kind = rand.uintLessThan(u8, 6);

        switch (kind) {
            0 => {
                // Sparse elements
                const n = rand.intRangeAtMost(usize, 1, 64);

                for (0..n) |_| {
                    const v = base + rand.uintLessThan(u32, 65536);

                    try addBoth(allocator, r, s, v);
                }
            },
            1 => {
                // Dense non-run strided block
                const start_off = rand.uintLessThan(u32, 40000);
                const stride = rand.intRangeAtMost(u32, 2, 5);
                const count = rand.intRangeAtMost(u32, 500, 4500);
                var off = start_off;

                for (0..count) |_| {
                    if (off >= 65536) break;
                    try addBoth(allocator, r, s, base + off);

                    off += stride;
                }
            },
            2 => {
                // Contiguous range (possibly spanning across chunk boundary)
                const a = rand.uintLessThan(u32, max_keys * 65536);
                const len = rand.intRangeAtMost(u32, 0, 20000);
                const b = @min(a + len, max_keys * 65536);

                try addRangeBoth(allocator, r, s, a, b);
            },
            3 => {
                // Remove single points
                const n = rand.intRangeAtMost(usize, 1, 32);

                for (0..n) |_| {
                    const v = base + rand.uintLessThan(u32, 65536);

                    try removeBoth(allocator, r, s, v);
                }
            },
            4 => {
                // Remove range (possibly spanning chunk boundaries)
                const a = rand.uintLessThan(u32, max_keys * 65536);
                const len = rand.intRangeAtMost(u32, 0, 12000);
                const b = @min(a + len, max_keys * 65536);

                try removeRangeBoth(allocator, r, s, a, b);
            },
            else => {
                // Closed range inside chunk
                const lo = rand.uintLessThan(u32, 65536);
                const hi = @min(lo + rand.uintLessThan(u32, 4096), 65535);

                try addRangeClosedBoth(allocator, r, s, base + lo, base + hi);
            },
        }
    }

    const opt_roll = rand.uintLessThan(u8, 100);

    if (opt_roll < 55) {
        _ = try r.runOptimize(allocator);
    } else if (opt_roll < 70) {
        _ = try r.removeRunCompression(allocator);
    }
}

test "roaring 500-case deterministic PRNG differential fuzz against ScalarBitSet" {
    const allocator = std.testing.allocator;
    var prng = std.Random.DefaultPrng.init(0x5eed_b175_0001_2026);
    const rand = prng.random();
    var r_a = initRoaring();

    defer r_a.deinit(allocator);

    var s_a = initScalar();

    defer s_a.deinit(allocator);

    var r_b = initRoaring();

    defer r_b.deinit(allocator);

    var s_b = initScalar();

    defer s_b.deinit(allocator);

    for (0..500) |_| {
        r_a.clearRetainingCapacity(allocator);
        s_a.clearRetainingCapacity();
        r_b.clearRetainingCapacity(allocator);
        s_b.clearRetainingCapacity();

        try populateRandomSet(allocator, rand, &r_a, &s_a, 7);
        try populateRandomSet(allocator, rand, &r_b, &s_b, 7);
        try assertParity(allocator, &r_a, &s_a);
        try assertParity(allocator, &r_b, &s_b);
        try checkPairOps(allocator, &r_a, &s_a, &r_b, &s_b);
    }
}
