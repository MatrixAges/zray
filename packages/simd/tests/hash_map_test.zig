const std = @import("std");
const simd = @import("simd");
const testing = std.testing;
const allocator = testing.allocator;
const Map = simd.SimdMap(u64, u64, simd.U64Context);
const Scalar = simd.SimdMapWithMode(u64, u64, simd.U64Context, true);

test "empty, reserve, update through pointers and clear" {
    var map = Map.init();

    defer map.deinit(allocator);

    try testing.expectEqual(0, map.capacity());
    try testing.expectEqual(0, map.count());
    try testing.expect(map.get(1) == null);
    try testing.expect(map.getPtr(1) == null);
    try testing.expect(!map.contains(1));
    try testing.expect(!map.remove(1));
    try map.ensureTotalCapacity(allocator, 14);
    try testing.expectEqual(16, map.capacity());
    for (0..14) |key| try map.put(allocator, key, key);

    const old = try map.getOrPut(allocator, 7);

    try testing.expect(old.found_existing);
    try testing.expectEqual(7, old.key_ptr.*);

    old.value_ptr.* = 88;

    try testing.expectEqual(88, map.get(7).?);
    try map.put(allocator, 7, 99);
    try testing.expectEqual(99, map.getPtr(7).?.*);
    try testing.expectEqual(14, map.count());
    try testing.expectEqual(16, map.capacity());

    map.clearRetainingCapacity();

    try testing.expectEqual(0, map.count());
    try testing.expectEqual(16, map.capacity());
    try testing.expect(!map.contains(7));

    const fresh = try map.getOrPut(allocator, 7);

    try testing.expect(!fresh.found_existing);

    fresh.value_ptr.* = 10;

    try testing.expectEqual(10, map.get(7).?);
}

test "borrowed byte keys compare by content" {
    var map = simd.SimdMap([]const u8, usize, simd.BytesContext).init();

    defer map.deinit(allocator);

    const key = try allocator.dupe(u8, "name");

    defer allocator.free(key);

    try map.put(allocator, "", 1);
    try map.put(allocator, "name", 2);
    try map.put(allocator, key, 3);
    try testing.expectEqual(2, map.count());
    try testing.expectEqual(3, map.get("name").?);
    try testing.expect(map.remove(key));
    try testing.expectEqual(1, map.get("").?);
}

const Collision = struct {
    pub fn hash(_: Collision, _: u64) u64 {
        return std.math.maxInt(u64);
    }
    pub fn eql(_: Collision, a: u64, b: u64) bool {
        return a == b;
    }
};

test "wrapped groups search past tombstones and reuse deleted slots" {
    inline for (.{ false, true }) |scalar| {
        var map = simd.SimdMapWithMode(u64, u64, Collision, scalar).init();

        defer map.deinit(allocator);

        for (0..56) |i| try map.put(allocator, i, i);
        try testing.expectEqual(64, map.capacity());
        for (0..24) |i| try testing.expect(map.remove(i));
        try testing.expect(!map.remove(0));
        try map.put(allocator, 55, 123);
        try testing.expectEqual(32, map.count());
        try testing.expectEqual(123, map.get(55).?);
        for (0..24) |i| try map.put(allocator, 100 + i, i);
        try testing.expectEqual(0, map.tombstones);
        try testing.expectEqual(64, map.capacity());
        for (0..24) |i| try testing.expect(map.remove(100 + i));
        try map.ensureTotalCapacity(allocator, 56);
        try testing.expectEqual(64, map.capacity());
        try testing.expectEqual(0, map.tombstones);
        for (24..55) |i| try testing.expectEqual(i, map.get(i).?);
        try testing.expectEqual(123, map.get(55).?);
    }
}

test "large growth and churn agree with scalar and expected values" {
    var map = Map.init();

    defer map.deinit(allocator);

    var scalar = Scalar.init();

    defer scalar.deinit(allocator);

    const n = 32768;

    for (0..n) |i| {
        try map.put(allocator, i, i + 1);
        try scalar.put(allocator, i, i + 1);
    }

    try testing.expect(std.math.isPowerOfTwo(map.capacity()));

    for (0..n) |i| {
        if (i % 3 == 0) {
            try testing.expect(map.remove(i));
            try testing.expect(scalar.remove(i));
        } else if (i % 5 == 0) {
            try map.put(allocator, i, 0);
            try scalar.put(allocator, i, 0);
        }
    }

    try testing.expectEqual(scalar.count(), map.count());

    for (0..n) |i| {
        const expected: ?u64 = if (i % 3 == 0) null else if (i % 5 == 0) 0 else i + 1;

        try testing.expectEqual(expected, map.get(i));
        try testing.expectEqual(expected, scalar.get(i));
    }
}

fn grow(a: std.mem.Allocator) !void {
    var map = Map.init();

    defer map.deinit(a);

    for (0..14) |i| try map.put(a, i, i);

    map.put(a, 14, 14) catch |err| {
        try testing.expectEqual(14, map.count());
        for (0..14) |i| try testing.expectEqual(i, map.get(i).?);

        return err;
    };
}

test "allocation failures preserve existing entries and release partial allocations" {
    try testing.checkAllAllocationFailures(allocator, grow, .{});
}

test "u32 map reserves from empty and rejects overflowing reservations" {
    const U32Map = simd.SimdMap(u32, u32, simd.U32Context);
    var map: U32Map = .empty;

    defer map.deinit(allocator);

    try map.ensureUnusedCapacity(allocator, 0);
    try testing.expectEqual(0, map.capacity());
    try map.ensureUnusedCapacity(allocator, 2);

    for ([_]u32{ 0, std.math.maxInt(u32) }) |key| {
        try testing.expectEqual(simd.U64Context.hash(.{}, key), simd.U32Context.hash(.{}, key));

        const item = map.getOrPutAssumeCapacity(key);

        try testing.expect(!item.found_existing);
        try testing.expectEqual(key, item.key_ptr.*);

        item.value_ptr.* = ~key;
    }

    try testing.expectError(error.OutOfMemory, map.ensureUnusedCapacity(allocator, std.math.maxInt(usize)));
    try testing.expectEqual(2, map.count());
    try testing.expectEqual(0, map.get(std.math.maxInt(u32)).?);
}

test "reserved batches replace tombstones at the load limit without growing" {
    inline for (.{ false, true }) |scalar| {
        const U32Map = simd.SimdMapWithMode(u32, u32, simd.U32Context, scalar);
        var map: U32Map = .empty;

        defer map.deinit(allocator);

        try map.ensureUnusedCapacity(allocator, 56);

        for (0..56) |i| {
            const key: u32 = @intCast(i);
            const item = map.getOrPutAssumeCapacity(key);

            item.value_ptr.* = key;
        }

        for (0..64) |round| {
            const start = round * 28;

            for (start..start + 28) |i| try testing.expect(map.remove(@intCast(i)));
            try map.ensureUnusedCapacity(allocator, 28);
            try testing.expectEqual(64, map.capacity());

            for (start + 28..start + 84) |i| {
                const key: u32 = @intCast(i);
                const item = map.getOrPutAssumeCapacity(key);

                try testing.expectEqual(i < start + 56, item.found_existing);

                if (item.found_existing) {
                    try testing.expectEqual(key, item.value_ptr.*);
                } else {
                    item.value_ptr.* = key;
                }
            }

            try testing.expectEqual(56, map.count());
        }
    }
}
