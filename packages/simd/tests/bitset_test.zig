const std = @import("std");
const simd = @import("simd");
const allocator = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

test "Roaring promotes only on distinct keys and demotes at 4096" {
    var set = simd.SimdBitSet.init();

    defer set.deinit(allocator);

    for (0..4096) |i| try set.set(allocator, @intCast(4095 - i));
    try set.set(allocator, 0);
    try expect(set.entries.items[0].chunk == .array);
    try set.set(allocator, 65535);
    try expect(set.entries.items[0].chunk == .bitset);
    try expectEqual(4097, set.count());

    set.unset(allocator, 1);

    try expect(set.entries.items[0].chunk == .array);
    try expect(set.isSet(65535));
    try expect(!set.isSet(1));

    var other = try set.clone(allocator);

    defer other.deinit(allocator);

    try set.set(allocator, 1);
    try set.intersectWith(allocator, &other);
    try expect(set.entries.items[0].chunk == .array);
    try expect(set.equals(&other));

    other.clearRetainingCapacity(allocator);

    try other.set(allocator, 1);
    try set.unionWith(allocator, &other);

    set.differenceWith(allocator, &other);

    try expect(set.entries.items[0].chunk == .array);
    try expectEqual(4096, set.count());
}

fn exercise(comptime Set: type) !Set {
    var a = Set.init();

    defer a.deinit(allocator);

    var b = Set.init();

    defer b.deinit(allocator);

    for (0..6000) |i| {
        try a.set(allocator, @intCast(i));
        try b.set(allocator, @intCast(i + 3000));
    }

    try a.set(allocator, 0xffffffff);
    try a.set(allocator, 65536);
    try b.set(allocator, 65536);
    try b.set(allocator, 131072);

    var merged = try a.clone(allocator);

    errdefer merged.deinit(allocator);

    try expect(merged.equals(&a));
    try merged.unionWith(allocator, &b);
    try expectEqual(9003, merged.count());
    try expect(!merged.equals(&a));
    try expectEqual(6002, a.count());

    var common = try a.clone(allocator);

    defer common.deinit(allocator);

    try common.intersectWith(allocator, &b);
    try expectEqual(3001, common.count());
    try expect(common.entries.items[0].chunk == .array);
    try expect(common.isSet(65536) and !common.isSet(0xffffffff));

    merged.differenceWith(allocator, &b);
    a.differenceWith(allocator, &common);

    try expect(merged.equals(&a));
    try expectEqual(3001, merged.count());
    try expect(merged.isSet(0xffffffff));

    a.differenceWith(allocator, &a);

    try expect(a.isEmpty());

    return merged;
}

test "multi-chunk set algebra agrees across vector and scalar paths" {
    var fast = try exercise(simd.BitSet(false));

    defer fast.deinit(allocator);

    var slow = try exercise(simd.BitSet(true));

    defer slow.deinit(allocator);

    for (0..10000) |i| {
        const bit: u32 = @intCast(i);

        try expectEqual(i < 3000, fast.isSet(bit));
        try expectEqual(slow.isSet(bit), fast.isSet(bit));
    }
}

test "dense setAssumeCapacity preserves independent bits across word boundaries" {
    const bits = [_]usize{ 0, 63, 64, 127, 128, 255 };

    inline for (.{ simd.DenseBitSet, simd.Dense(true) }) |Dense| {
        var set = try Dense.initZero(allocator, 256);

        defer set.deinit(allocator);

        for (bits) |bit| {
            try expect(!set.isSet(bit));

            set.setAssumeCapacity(bit);
        }

        for (bits) |bit| {
            try expect(set.isSet(bit));

            set.unset(bit);

            try expect(!set.isSet(bit));
        }
    }
}

fn denseOps(comptime Set: type) !Set {
    var a = try Set.initZero(allocator, 10000);

    errdefer a.deinit(allocator);

    var b = Set.init();

    defer b.deinit(allocator);

    for (0..10000) |i| {
        if (i % 2 == 0) try a.set(allocator, i);
        if (i % 3 == 0) try b.set(allocator, i);
    }

    try b.set(allocator, 11000);
    try expectEqual(5000, a.count());
    try a.unionWith(allocator, &b);
    try expectEqual(6668, a.count());

    a.intersectWith(&b);

    try expect(a.equals(&b));

    a.unset(11000);
    b.unset(11000);

    try a.ensureBits(allocator, 20000);
    try expect(a.equals(&b));

    b.clear();

    try expect(b.isEmpty());
    try b.set(allocator, 3);

    a.differenceWith(&b);

    try expectEqual(3333, a.count());
    try expect(!a.isSet(3));

    return a;
}

test "dense scalar and SIMD agree with partial vectors and unequal capacities" {
    var fast = try denseOps(simd.DenseBitSet);

    defer fast.deinit(allocator);

    var slow = try denseOps(simd.Dense(true));

    defer slow.deinit(allocator);

    try std.testing.expectEqualSlices(u64, slow.words, fast.words);
}
