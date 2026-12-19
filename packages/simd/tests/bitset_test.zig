const std = @import("std");
const simd = @import("simd");
const bitset = simd.bitset;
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
    try set.differenceWith(allocator, &other);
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
    try merged.differenceWith(allocator, &b);
    try a.differenceWith(allocator, &common);
    try expect(merged.equals(&a));
    try expectEqual(3001, merged.count());
    try expect(merged.isSet(0xffffffff));
    try a.differenceWith(allocator, &a);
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

// ============================================================================
// Independent Scalar Oracle for Differential CRoaring Verification
// ============================================================================

const ScalarOracle = struct {
    words: std.ArrayList(u64) = .empty,
    fn deinit(self: *ScalarOracle) void {
        self.words.deinit(allocator);
    }

    fn clearRetainingCapacity(self: *ScalarOracle) void {
        self.words.clearRetainingCapacity();
    }

    fn ensureWordLen(self: *ScalarOracle, needed_len: usize) !void {
        if (needed_len <= self.words.items.len) return;

        const old_len = self.words.items.len;

        try self.words.resize(allocator, needed_len);

        @memset(self.words.items[old_len..needed_len], 0);
    }
    fn trimTrailingZeros(self: *ScalarOracle) void {
        var n = self.words.items.len;

        while (n > 0 and self.words.items[n - 1] == 0) : (n -= 1) {}

        self.words.items.len = n;
    }
    fn add(self: *ScalarOracle, value: u32) !void {
        const w: usize = @intCast(value >> 6);

        try self.ensureWordLen(w + 1);

        self.words.items[w] |= @as(u64, 1) << @truncate(value);
    }
    fn addRange(self: *ScalarOracle, min: u32, max_exclusive: u32) !void {
        if (min >= max_exclusive) return;
        try self.addRangeClosed(min, max_exclusive - 1);
    }
    fn addRangeClosed(self: *ScalarOracle, min: u32, max_inclusive: u32) !void {
        if (min > max_inclusive) return;

        const w0: usize = @intCast(min >> 6);
        const w1: usize = @intCast(max_inclusive >> 6);

        try self.ensureWordLen(w1 + 1);

        const first_mask: u64 = (~@as(u64, 0)) << @truncate(min);
        const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max_inclusive & 63));

        if (w0 == w1) {
            self.words.items[w0] |= (first_mask & last_mask);
        } else {
            self.words.items[w0] |= first_mask;

            @memset(self.words.items[w0 + 1 .. w1], ~@as(u64, 0));

            self.words.items[w1] |= last_mask;
        }
    }

    fn remove(self: *ScalarOracle, value: u32) void {
        const w: usize = @intCast(value >> 6);

        if (w >= self.words.items.len) return;

        self.words.items[w] &= ~(@as(u64, 1) << @truncate(value));

        self.trimTrailingZeros();
    }

    fn removeRange(self: *ScalarOracle, min: u32, max_exclusive: u32) void {
        if (min >= max_exclusive or self.words.items.len == 0) return;

        const max_inclusive: u32 = max_exclusive - 1;
        const w0: usize = @intCast(min >> 6);

        if (w0 >= self.words.items.len) return;

        const w1_raw: usize = @intCast(max_inclusive >> 6);
        const first_mask: u64 = (~@as(u64, 0)) << @truncate(min);
        const last_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (max_inclusive & 63));

        if (w1_raw >= self.words.items.len) {
            self.words.items[w0] &= ~first_mask;

            @memset(self.words.items[w0 + 1 ..], 0);
        } else if (w0 == w1_raw) {
            self.words.items[w0] &= ~(first_mask & last_mask);
        } else {
            self.words.items[w0] &= ~first_mask;

            @memset(self.words.items[w0 + 1 .. w1_raw], 0);

            self.words.items[w1_raw] &= ~last_mask;
        }

        self.trimTrailingZeros();
    }

    fn contains(self: *const ScalarOracle, value: u32) bool {
        const w: usize = @intCast(value >> 6);

        if (w >= self.words.items.len) return false;

        return (self.words.items[w] & (@as(u64, 1) << @truncate(value))) != 0;
    }
    fn cardinality(self: *const ScalarOracle) u64 {
        var total: u64 = 0;

        for (self.words.items) |w| total += @popCount(w);

        return total;
    }
    fn equals(self: *const ScalarOracle, other: *const ScalarOracle) bool {
        const common = @min(self.words.items.len, other.words.items.len);

        for (0..common) |i| {
            if (self.words.items[i] != other.words.items[i]) return false;
        }

        for (self.words.items[common..]) |w| {
            if (w != 0) return false;
        }

        for (other.words.items[common..]) |w| {
            if (w != 0) return false;
        }

        return true;
    }
    fn rank(self: *const ScalarOracle, value: u32) u64 {
        const w: usize = @intCast(value >> 6);

        if (w >= self.words.items.len) return self.cardinality();

        var total: u64 = 0;

        for (self.words.items[0..w]) |word| total += @popCount(word);

        const end_mask: u64 = (~@as(u64, 0)) >> @intCast(63 - (value & 63));
        total += @popCount(self.words.items[w] & end_mask);

        return total;
    }
    fn select(self: *const ScalarOracle, idx: u64) ?u32 {
        var rem = idx;

        for (self.words.items, 0..) |w, wi| {
            const p: u64 = @popCount(w);

            if (rem < p) {
                var x = w;
                var k: u32 = @intCast(rem);

                while (k > 0) : (k -= 1) x &= x - 1;

                return @intCast((wi << 6) | @ctz(x));
            }

            rem -= p;
        }

        return null;
    }
    fn toArray(self: *const ScalarOracle) ![]u32 {
        const card = self.cardinality();
        const out = try allocator.alloc(u32, @intCast(card));
        var pos: usize = 0;

        for (self.words.items, 0..) |w, wi| {
            var word = w;
            const base: u32 = @intCast(wi << 6);

            while (word != 0) {
                out[pos] = base | @as(u32, @ctz(word));
                pos += 1;
                word &= word - 1;
            }
        }

        return out;
    }
    fn unionOf(a: *const ScalarOracle, b: *const ScalarOracle) !ScalarOracle {
        const len = @max(a.words.items.len, b.words.items.len);
        var out = ScalarOracle{};

        errdefer out.deinit();

        try out.words.resize(allocator, len);

        for (0..len) |i| {
            const wa = if (i < a.words.items.len) a.words.items[i] else 0;
            const wb = if (i < b.words.items.len) b.words.items[i] else 0;

            out.words.items[i] = wa | wb;
        }

        out.trimTrailingZeros();

        return out;
    }
    fn intersectOf(a: *const ScalarOracle, b: *const ScalarOracle) !ScalarOracle {
        const len = @min(a.words.items.len, b.words.items.len);
        var out = ScalarOracle{};

        errdefer out.deinit();

        try out.words.resize(allocator, len);

        for (0..len) |i| {
            out.words.items[i] = a.words.items[i] & b.words.items[i];
        }

        out.trimTrailingZeros();

        return out;
    }
    fn differenceOf(a: *const ScalarOracle, b: *const ScalarOracle) !ScalarOracle {
        const len = a.words.items.len;
        var out = ScalarOracle{};

        errdefer out.deinit();

        try out.words.resize(allocator, len);

        for (0..len) |i| {
            const wb = if (i < b.words.items.len) b.words.items[i] else 0;

            out.words.items[i] = a.words.items[i] & ~wb;
        }

        out.trimTrailingZeros();

        return out;
    }
    fn xorOf(a: *const ScalarOracle, b: *const ScalarOracle) !ScalarOracle {
        const len = @max(a.words.items.len, b.words.items.len);
        var out = ScalarOracle{};

        errdefer out.deinit();

        try out.words.resize(allocator, len);

        for (0..len) |i| {
            const wa = if (i < a.words.items.len) a.words.items[i] else 0;
            const wb = if (i < b.words.items.len) b.words.items[i] else 0;

            out.words.items[i] = wa ^ wb;
        }

        out.trimTrailingZeros();

        return out;
    }
    fn andCardinality(a: *const ScalarOracle, b: *const ScalarOracle) u64 {
        const len = @min(a.words.items.len, b.words.items.len);
        var total: u64 = 0;

        for (0..len) |i| total += @popCount(a.words.items[i] & b.words.items[i]);

        return total;
    }
    fn orCardinality(a: *const ScalarOracle, b: *const ScalarOracle) u64 {
        const common = @min(a.words.items.len, b.words.items.len);
        var total: u64 = 0;

        for (0..common) |i| total += @popCount(a.words.items[i] | b.words.items[i]);
        for (a.words.items[common..]) |w| total += @popCount(w);
        for (b.words.items[common..]) |w| total += @popCount(w);

        return total;
    }
};

fn assertParity(r: anytype, s: *const ScalarOracle) !void {
    const r_card = r.cardinality();
    const s_card = s.cardinality();

    try expectEqual(s_card, r_card);
    try expectEqual(s_card, r.count());
    try expectEqual(s_card == 0, r.isEmpty());
    try expectEqual(s_card, r.stats().cardinality);

    const r_arr = try r.toArray(allocator);

    defer allocator.free(r_arr);

    const s_arr = try s.toArray();

    defer allocator.free(s_arr);

    try expectEqual(s_card, @as(u64, @intCast(s_arr.len)));
    try std.testing.expectEqualSlices(u32, s_arr, r_arr);
    try expectEqual(s.contains(0), r.contains(0));
    try expectEqual(s.contains(0), r.isSet(0));
    try expectEqual(s.rank(0), r.rank(0));
    try expectEqual(s.contains(0xFFFF_FFFF), r.contains(0xFFFF_FFFF));
    try expectEqual(s.rank(0xFFFF_FFFF), r.rank(0xFFFF_FFFF));
    try expectEqual(@as(?u32, null), r.select(@intCast(r_arr.len)));
    try expectEqual(@as(?u32, null), s.select(@intCast(s_arr.len)));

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

            try expectEqual(@as(?u32, v), r.select(@intCast(idx)));
            try expectEqual(@as(?u32, v), s.select(@intCast(idx)));
            try expect(r.contains(v));
            try expectEqual(s.rank(v), r.rank(v));

            if (v > 0) {
                try expectEqual(s.contains(v - 1), r.contains(v - 1));
                try expectEqual(s.rank(v - 1), r.rank(v - 1));
            }

            if (v < std.math.maxInt(u32)) {
                try expectEqual(s.contains(v + 1), r.contains(v + 1));
                try expectEqual(s.rank(v + 1), r.rank(v + 1));
            }
        }
    }
}

fn checkPairOps(comptime Set: type, r_a: *const Set, s_a: *const ScalarOracle, r_b: *const Set, s_b: *const ScalarOracle) !void {
    try expectEqual(s_a.equals(s_b), r_a.equals(r_b));
    try expectEqual(s_b.equals(s_a), r_b.equals(r_a));

    var r_union = try Set.unionOf(allocator, r_a, r_b);

    defer r_union.deinit(allocator);

    var s_union = try ScalarOracle.unionOf(s_a, s_b);

    defer s_union.deinit();

    try assertParity(&r_union, &s_union);

    {
        var r_in = try r_a.clone(allocator);

        defer r_in.deinit(allocator);

        try r_in.unionWith(allocator, r_b);
        try expect(r_in.equals(&r_union));
        try assertParity(&r_in, &s_union);
    }

    var r_inter = try Set.intersectOf(allocator, r_a, r_b);

    defer r_inter.deinit(allocator);

    var s_inter = try ScalarOracle.intersectOf(s_a, s_b);

    defer s_inter.deinit();

    try assertParity(&r_inter, &s_inter);

    {
        var r_in = try r_a.clone(allocator);

        defer r_in.deinit(allocator);

        try r_in.intersectWith(allocator, r_b);
        try expect(r_in.equals(&r_inter));
        try assertParity(&r_in, &s_inter);
    }

    var r_diff = try Set.differenceOf(allocator, r_a, r_b);

    defer r_diff.deinit(allocator);

    var s_diff = try ScalarOracle.differenceOf(s_a, s_b);

    defer s_diff.deinit();

    try assertParity(&r_diff, &s_diff);

    {
        var r_in = try r_a.clone(allocator);

        defer r_in.deinit(allocator);

        try r_in.differenceWith(allocator, r_b);
        try expect(r_in.equals(&r_diff));
        try assertParity(&r_in, &s_diff);
    }

    var r_xor = try Set.xorOf(allocator, r_a, r_b);

    defer r_xor.deinit(allocator);

    var s_xor = try ScalarOracle.xorOf(s_a, s_b);

    defer s_xor.deinit();

    try assertParity(&r_xor, &s_xor);
    {
        var r_in = try r_a.clone(allocator);

        defer r_in.deinit(allocator);

        try r_in.xorWith(allocator, r_b);
        try expect(r_in.equals(&r_xor));
        try assertParity(&r_in, &s_xor);
    }

    const r_and_card = Set.andCardinality(r_a, r_b);
    const s_and_card = ScalarOracle.andCardinality(s_a, s_b);

    try expectEqual(s_and_card, r_and_card);
    try expectEqual(r_inter.cardinality(), r_and_card);

    const r_or_card = Set.orCardinality(r_a, r_b);
    const s_or_card = ScalarOracle.orCardinality(s_a, s_b);

    try expectEqual(s_or_card, r_or_card);
    try expectEqual(r_union.cardinality(), r_or_card);
}

fn assertExhaustiveRankSelect(r: anytype, s: *const ScalarOracle) !void {
    const arr = try s.toArray();

    defer allocator.free(arr);

    for (arr, 0..) |v, idx| {
        try expectEqual(@as(?u32, v), r.select(@intCast(idx)));
        try expectEqual(s.rank(v), r.rank(v));

        if (v > 0) {
            try expectEqual(s.contains(v - 1), r.contains(v - 1));
            try expectEqual(s.rank(v - 1), r.rank(v - 1));
        }
    }
}

test "roaring exhaustive 3x3 container matrix across array, bitset, and run" {
    inline for (.{ simd.BitSet(false), simd.BitSet(true) }) |Set| {
        var r_arr = Set.init();

        defer r_arr.deinit(allocator);

        var s_arr = ScalarOracle{};

        defer s_arr.deinit();

        var r_bmp = Set.init();

        defer r_bmp.deinit(allocator);

        var s_bmp = ScalarOracle{};

        defer s_bmp.deinit();

        var r_run = Set.init();

        defer r_run.deinit(allocator);

        var s_run = ScalarOracle{};

        defer s_run.deinit();

        const keys = [_]u16{ 0, 2 };

        for (keys) |k| {
            const base: u32 = @as(u32, k) << 16;
            var arr_vals: [300]u32 = undefined;

            for (0..300) |i| {
                const v = base + @as(u32, @intCast(i * 197 + 13));

                arr_vals[i] = v;

                try s_arr.add(v);
            }

            try r_arr.addMany(allocator, &arr_vals);

            for (0..5000) |i| {
                const v = base + @as(u32, @intCast(i * 10 + (if (k == 2) @as(usize, 5) else 0)));

                try r_bmp.add(allocator, v);
                try s_bmp.add(v);
            }

            try r_run.addRange(allocator, base + 100, base + 5000);
            try s_run.addRange(base + 100, base + 5000);
            try r_run.addRange(allocator, base + 10000, base + 15000);
            try s_run.addRange(base + 10000, base + 15000);
            try r_run.addRange(allocator, base + 20000, base + 20500);
            try s_run.addRange(base + 20000, base + 20500);
            try r_run.addRange(allocator, base + 40000, base + 42000);
            try s_run.addRange(base + 40000, base + 42000);
        }

        try expect(try r_run.runOptimize(allocator));
        try expectEqual(@as(?simd.ContainerKind, .array), r_arr.containerKindForKey(0));
        try expectEqual(@as(?simd.ContainerKind, .array), r_arr.containerKindForKey(2));
        try expectEqual(@as(?simd.ContainerKind, null), r_arr.containerKindForKey(1));
        try expectEqual(@as(?simd.ContainerKind, .bitset), r_bmp.containerKindForKey(0));
        try expectEqual(@as(?simd.ContainerKind, .bitset), r_bmp.containerKindForKey(2));
        try expectEqual(@as(?simd.ContainerKind, .run), r_run.containerKindForKey(0));
        try expectEqual(@as(?simd.ContainerKind, .run), r_run.containerKindForKey(2));

        // Cross-container equality: .run vs .bitset and .run vs .array
        {
            var r_run_uncompressed = try r_run.clone(allocator);

            defer r_run_uncompressed.deinit(allocator);

            try expect(try r_run_uncompressed.removeRunCompression(allocator));
            try expectEqual(@as(?simd.ContainerKind, .bitset), r_run_uncompressed.containerKindForKey(0));
            try expect(r_run.equals(&r_run_uncompressed));
            try expect(r_run_uncompressed.equals(&r_run));

            var r_small_arr = Set.init();

            defer r_small_arr.deinit(allocator);

            try r_small_arr.addRange(allocator, 1000, 1120);

            var r_small_run = try r_small_arr.clone(allocator);

            defer r_small_run.deinit(allocator);

            try expect(try r_small_run.runOptimize(allocator));
            try expectEqual(@as(?simd.ContainerKind, .array), r_small_arr.containerKindForKey(0));
            try expectEqual(@as(?simd.ContainerKind, .run), r_small_run.containerKindForKey(0));
            try expect(r_small_arr.equals(&r_small_run));
            try expect(r_small_run.equals(&r_small_arr));
        }

        try assertParity(&r_arr, &s_arr);
        try assertParity(&r_bmp, &s_bmp);
        try assertParity(&r_run, &s_run);
        try assertExhaustiveRankSelect(&r_arr, &s_arr);
        try assertExhaustiveRankSelect(&r_bmp, &s_bmp);
        try assertExhaustiveRankSelect(&r_run, &s_run);

        const r_sets = [_]*const Set{ &r_arr, &r_bmp, &r_run };
        const s_sets = [_]*const ScalarOracle{ &s_arr, &s_bmp, &s_run };

        for (r_sets, s_sets) |ra, sa| {
            for (r_sets, s_sets) |rb, sb| {
                try checkPairOps(Set, ra, sa, rb, sb);
            }
        }
    }
}

test "roaring array-array galloping and Vec8u16 intersection paths" {
    inline for (.{ simd.BitSet(false), simd.BitSet(true) }) |Set| {
        var r_short = Set.init();

        defer r_short.deinit(allocator);

        var s_short = ScalarOracle{};

        defer s_short.deinit();

        var r_long = Set.init();

        defer r_long.deinit(allocator);

        var s_long = ScalarOracle{};

        defer s_long.deinit();

        for (0..10) |i| {
            const v: u32 = @intCast(i * 1000 + 50);

            try r_short.add(allocator, v);
            try s_short.add(v);
        }

        for (0..2000) |i| {
            const v: u32 = @intCast(i * 20);

            try r_long.add(allocator, v);
            try s_long.add(v);
        }

        // long.len (2000) >= short.len * 64 (640) -> galloping path
        try checkPairOps(Set, &r_short, &s_short, &r_long, &s_long);

        var r_med = Set.init();

        defer r_med.deinit(allocator);

        var s_med = ScalarOracle{};

        defer s_med.deinit();

        for (0..200) |i| {
            const v: u32 = @intCast(i * 50);

            try r_med.add(allocator, v);
            try s_med.add(v);
        }

        // long.len (2000) < med.len * 64 (12800) -> Vec8u16 merge path
        try checkPairOps(Set, &r_med, &s_med, &r_long, &s_long);
    }
}

test "roaring runOptimize, removeRunCompression, coalescing, splitting, and u32 max boundaries" {
    // 1. Empty and u32 max boundaries
    {
        var r_empty = simd.SimdBitSet.init();

        defer r_empty.deinit(allocator);

        var s_empty = ScalarOracle{};

        defer s_empty.deinit();

        try expect(r_empty.isEmpty());
        try expectEqual(@as(u64, 0), r_empty.cardinality());
        try expectEqual(@as(?simd.ContainerKind, null), r_empty.containerKindForKey(0));

        const st: simd.RoaringStats = r_empty.stats();

        try expectEqual(@as(usize, 0), st.array_containers);
        try expectEqual(@as(usize, 0), st.bitmap_containers);
        try expectEqual(@as(usize, 0), st.run_containers);
        try expectEqual(@as(u64, 0), st.cardinality);
        try assertParity(&r_empty, &s_empty);
        try checkPairOps(simd.SimdBitSet, &r_empty, &s_empty, &r_empty, &s_empty);
        try r_empty.addRange(allocator, 100, 100);
        try r_empty.addRange(allocator, 200, 100);
        try r_empty.removeRange(allocator, 100, 100);
        try r_empty.removeRange(allocator, 200, 100);
        try expect(r_empty.isEmpty());

        for ([_]u32{ 0, 65535, 65536, 0xFFFF_FFFE, 0xFFFF_FFFF }) |v| {
            try r_empty.add(allocator, v);
            try s_empty.add(v);
        }

        try assertParity(&r_empty, &s_empty);
        try expectEqual(@as(?simd.ContainerKind, .array), r_empty.containerKindForKey(0));
        try expectEqual(@as(?simd.ContainerKind, .array), r_empty.containerKindForKey(1));
        try expectEqual(@as(?simd.ContainerKind, .array), r_empty.containerKindForKey(0xFFFF));
        try r_empty.addRangeClosed(allocator, 0xFFFF_FFF0, 0xFFFF_FFFF);
        try s_empty.addRangeClosed(0xFFFF_FFF0, 0xFFFF_FFFF);
        try r_empty.removeRange(allocator, 0xFFFF_FFF4, 0xFFFF_FFFF);

        s_empty.removeRange(0xFFFF_FFF4, 0xFFFF_FFFF);

        try expect(r_empty.contains(0xFFFF_FFFF));

        r_empty.remove(allocator, 0xFFFF_FFFF);
        s_empty.remove(0xFFFF_FFFF);

        try assertParity(&r_empty, &s_empty);

        r_empty.clearRetainingCapacity(allocator);
        s_empty.clearRetainingCapacity();

        try assertParity(&r_empty, &s_empty);
        try r_empty.add(allocator, 42);
        try s_empty.add(42);
        try assertParity(&r_empty, &s_empty);
    }

    // 2. Full chunk via addRangeClosed(0, 65535) and runOptimize idempotence
    {
        var r_full = simd.SimdBitSet.init();

        defer r_full.deinit(allocator);

        var s_full = ScalarOracle{};

        defer s_full.deinit();

        try r_full.addRangeClosed(allocator, 0, 65535);
        try s_full.addRangeClosed(0, 65535);
        try expect(try r_full.runOptimize(allocator));

        const full_stats = r_full.stats();

        try expect(try r_full.runOptimize(allocator));
        try expectEqual(full_stats, r_full.stats());
        try expectEqual(@as(u64, 65536), r_full.cardinality());
        try expectEqual(@as(?simd.ContainerKind, .run), r_full.containerKindForKey(0));
        try expectEqual(@as(usize, 1), r_full.stats().run_containers);
        try expectEqual(@as(u64, 65536), r_full.rank(65535));
        try expectEqual(@as(u64, 65536), r_full.rank(65536));
        try expectEqual(@as(?u32, 0), r_full.select(0));
        try expectEqual(@as(?u32, 65535), r_full.select(65535));
        try expectEqual(@as(?u32, null), r_full.select(65536));
        try assertParity(&r_full, &s_full);
    }

    // 3. Adjacent run coalescing, middle splitting, removeRunCompression, and RUN_MAX_COUNT overflow
    {
        var r = simd.SimdBitSet.init();

        defer r.deinit(allocator);

        var s = ScalarOracle{};

        defer s.deinit();

        try r.addRange(allocator, 10, 21);
        try s.addRange(10, 21);
        try r.addRange(allocator, 21, 31);
        try s.addRange(21, 31);
        try r.addRange(allocator, 31, 50);
        try s.addRange(31, 50);
        try expect(try r.runOptimize(allocator));

        const adj_stats = r.stats();

        try expect(try r.runOptimize(allocator));
        try expectEqual(adj_stats, r.stats());
        try expectEqual(@as(?simd.ContainerKind, .run), r.containerKindForKey(0));
        try expectEqual(@as(usize, 1), r.entries.items[0].chunk.run.runs.items.len);
        try assertParity(&r, &s);

        // Split run in the middle by single point and sub-range, then coalesce back
        r.remove(allocator, 25);
        s.remove(25);

        try r.removeRange(allocator, 32, 38);

        s.removeRange(32, 38);

        try expectEqual(@as(usize, 3), r.entries.items[0].chunk.run.runs.items.len);
        try r.add(allocator, 25);
        try s.add(25);
        try expectEqual(@as(usize, 2), r.entries.items[0].chunk.run.runs.items.len);
        try assertParity(&r, &s);
        try expect(try r.removeRunCompression(allocator));
        try expect(!try r.removeRunCompression(allocator));
        try expectEqual(@as(?simd.ContainerKind, .array), r.containerKindForKey(0));
        try assertParity(&r, &s);

        var r_big = simd.SimdBitSet.init();

        defer r_big.deinit(allocator);

        var s_big = ScalarOracle{};

        defer s_big.deinit();

        try r_big.addRange(allocator, 1000, 11000);
        try s_big.addRange(1000, 11000);
        try expect(try r_big.runOptimize(allocator));
        try expectEqual(@as(?simd.ContainerKind, .run), r_big.containerKindForKey(0));
        try expect(try r_big.removeRunCompression(allocator));
        try expectEqual(@as(?simd.ContainerKind, .bitset), r_big.containerKindForKey(0));
        try assertParity(&r_big, &s_big);

        // Exceeding RUN_MAX_COUNT (2048) falls back cleanly to non-run container
        var r_many_runs = simd.SimdBitSet.init();

        defer r_many_runs.deinit(allocator);

        var s_many_runs = ScalarOracle{};

        defer s_many_runs.deinit();

        try r_many_runs.addRange(allocator, 0, 10000);
        try s_many_runs.addRange(0, 10000);
        try expect(try r_many_runs.runOptimize(allocator));
        try expectEqual(@as(?simd.ContainerKind, .run), r_many_runs.containerKindForKey(0));

        var hole: u32 = 1;

        while (hole < 4200) : (hole += 2) {
            r_many_runs.remove(allocator, hole);
            s_many_runs.remove(hole);
        }

        try expect(r_many_runs.containerKindForKey(0) != .run);
        try assertParity(&r_many_runs, &s_many_runs);
    }

    // Verify RUN_MAX_COUNT constant matches CRoaring standard
    try expectEqual(@as(usize, 2048), bitset.RUN_MAX_COUNT);
}

fn populateRandomTriplet(
    rand: std.Random,
    r_fast: *simd.BitSet(false),
    r_slow: *simd.BitSet(true),
    s: *ScalarOracle,
    max_keys: u32,
) !void {
    const ops = rand.intRangeAtMost(usize, 0, 28);

    for (0..ops) |_| {
        const key = rand.uintLessThan(u32, max_keys);
        const base = key << 16;
        const kind = rand.uintLessThan(u8, 6);

        switch (kind) {
            0 => {
                const n = rand.intRangeAtMost(usize, 1, 64);

                for (0..n) |_| {
                    const v = base + rand.uintLessThan(u32, 65536);

                    try r_fast.add(allocator, v);
                    try r_slow.add(allocator, v);
                    try s.add(v);
                }
            },
            1 => {
                const start_off = rand.uintLessThan(u32, 40000);
                const stride = rand.intRangeAtMost(u32, 2, 5);
                const n = rand.intRangeAtMost(u32, 500, 4500);
                var off = start_off;

                for (0..n) |_| {
                    if (off >= 65536) break;

                    const v = base + off;

                    try r_fast.add(allocator, v);
                    try r_slow.add(allocator, v);
                    try s.add(v);

                    off += stride;
                }
            },
            2 => {
                const a = rand.uintLessThan(u32, max_keys * 65536);
                const len = rand.intRangeAtMost(u32, 0, 20000);
                const b = @min(a + len, max_keys * 65536);

                try r_fast.addRange(allocator, a, b);
                try r_slow.addRange(allocator, a, b);
                try s.addRange(a, b);
            },
            3 => {
                const n = rand.intRangeAtMost(usize, 1, 32);

                for (0..n) |_| {
                    const v = base + rand.uintLessThan(u32, 65536);

                    r_fast.remove(allocator, v);
                    r_slow.remove(allocator, v);
                    s.remove(v);
                }
            },
            4 => {
                const a = rand.uintLessThan(u32, max_keys * 65536);
                const len = rand.intRangeAtMost(u32, 0, 12000);
                const b = @min(a + len, max_keys * 65536);

                try r_fast.removeRange(allocator, a, b);
                try r_slow.removeRange(allocator, a, b);

                s.removeRange(a, b);
            },
            else => {
                const lo = rand.uintLessThan(u32, 65536);
                const hi = @min(lo + rand.uintLessThan(u32, 4096), 65535);

                try r_fast.addRangeClosed(allocator, base + lo, base + hi);
                try r_slow.addRangeClosed(allocator, base + lo, base + hi);
                try s.addRangeClosed(base + lo, base + hi);
            },
        }
    }

    const opt_roll = rand.uintLessThan(u8, 100);

    if (opt_roll < 55) {
        const fast_opt = try r_fast.runOptimize(allocator);
        const slow_opt = try r_slow.runOptimize(allocator);

        try expectEqual(slow_opt, fast_opt);
    } else if (opt_roll < 70) {
        const fast_rem = try r_fast.removeRunCompression(allocator);
        const slow_rem = try r_slow.removeRunCompression(allocator);

        try expectEqual(slow_rem, fast_rem);
    }
}

test "roaring SIMD BitSet(false) vs scalar BitSet(true) 200-pair PRNG differential fuzz" {
    var prng = std.Random.DefaultPrng.init(0x5eed_b175_0001_2026);
    const rand = prng.random();
    var fast_a = simd.BitSet(false).init();

    defer fast_a.deinit(allocator);

    var slow_a = simd.BitSet(true).init();

    defer slow_a.deinit(allocator);

    var oracle_a = ScalarOracle{};

    defer oracle_a.deinit();

    var fast_b = simd.BitSet(false).init();

    defer fast_b.deinit(allocator);

    var slow_b = simd.BitSet(true).init();

    defer slow_b.deinit(allocator);

    var oracle_b = ScalarOracle{};

    defer oracle_b.deinit();

    for (0..200) |_| {
        fast_a.clearRetainingCapacity(allocator);
        slow_a.clearRetainingCapacity(allocator);
        oracle_a.clearRetainingCapacity();
        fast_b.clearRetainingCapacity(allocator);
        slow_b.clearRetainingCapacity(allocator);
        oracle_b.clearRetainingCapacity();

        try populateRandomTriplet(rand, &fast_a, &slow_a, &oracle_a, 7);
        try populateRandomTriplet(rand, &fast_b, &slow_b, &oracle_b, 7);
        try expectEqual(slow_a.stats(), fast_a.stats());
        try expectEqual(slow_b.stats(), fast_b.stats());
        try assertParity(&fast_a, &oracle_a);
        try assertParity(&slow_a, &oracle_a);
        try assertParity(&fast_b, &oracle_b);
        try assertParity(&slow_b, &oracle_b);
        try checkPairOps(simd.BitSet(false), &fast_a, &oracle_a, &fast_b, &oracle_b);
        try checkPairOps(simd.BitSet(true), &slow_a, &oracle_a, &slow_b, &oracle_b);
    }
}
