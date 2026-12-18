const std = @import("std");
const testing = std.testing;
const ops = @import("ops_program");

fn sample(data: []const u8) ops.Input {
    return .{
        .bytes = data,
        .index = 5,
        .x_bool = true,
        .x_u8 = 3,
        .x_u16 = 4567,
        .x_u32 = 3000000000,
        .x_u64 = 1 << 54,
        .x_i32 = -12345,
        .x_i64 = -9000000000,
        .x_f32 = 2.0,
        .x_f64 = -0.125,
    };
}

test "splat preserves all elements across every width and scalar type" {
    @setEvalBranchQuota(100000);

    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const input = sample(&@as([64]u8, @splat(97)));
    const out = try ops.execute(&arena, input);

    inline for (.{ bool, u8, u16, u32, u64, i32, i64, f32, f64 }) |T| {
        inline for (.{ 2, 4, 8, 16, 32, 64 }) |n| {
            const field = std.fmt.comptimePrint("{s}_{d}", .{ @typeName(T), n });
            const lanes: [n]T = @field(out, field);

            for (lanes) |value| try testing.expectEqual(@field(input, "x_" ++ @typeName(T)), value);
        }
    }
}

fn update(initial: u8, b: u8) u8 {
    var x = initial;

    for (0..2) |_| {
        x += b;
        x -= initial;
        x *= b;
        x &= 255;
        x |= initial;
        x ^= b;
        x <<= 1;
        x >>= 1;
        x +%= 255;
        x -%= b;
        x *%= initial;
        x = if (x < b) 0 else x - b;
    }

    return x;
}

test "lane arithmetic, predicates, selection, updates and reductions" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const input = sample(&@as([64]u8, @splat(97)));
    const out = try ops.execute(&arena, input);
    const b = input.x_u8;
    const arithmetic: [4]u8 = out.arithmetic;
    const wrapped: [4]u8 = out.wrapped;
    const saturated: [4]u8 = out.saturated;
    const bits: [4]u8 = out.bits;
    const shifts: [4]u8 = out.shifts;
    const updated: [4]u8 = out.updated;
    const selected: [4]u8 = out.selected;
    const mask_eq: [4]bool = out.mask_eq;
    const mask_ne: [4]bool = out.mask_ne;
    const mask_lt: [4]bool = out.mask_lt;
    const mask_lteq: [4]bool = out.mask_lteq;
    const mask_gt: [4]bool = out.mask_gt;
    const mask_gteq: [4]bool = out.mask_gteq;

    for ([_]u8{ 1, 3, 5, 7 }, 0..) |a, i| {
        try testing.expectEqual((a + b) * b - a, arithmetic[i]);
        try testing.expectEqual(((a +% 255) -% b) *% 255, wrapped[i]);
        try testing.expectEqual(if (a < b) @as(u8, 0) else a - b, saturated[i]);
        try testing.expectEqual((a & b) | (~a ^ b), bits[i]);
        try testing.expectEqual((a << 2) >> @intCast(b), shifts[i]);
        try testing.expectEqual(update(a, b), updated[i]);
        try testing.expectEqual(@max(a, b), selected[i]);
        try testing.expectEqual(a == b, mask_eq[i]);
        try testing.expectEqual(a != b, mask_ne[i]);
        try testing.expectEqual(a < b, mask_lt[i]);
        try testing.expectEqual(a <= b, mask_lteq[i]);
        try testing.expectEqual(a > b, mask_gt[i]);
        try testing.expectEqual(a >= b, mask_gteq[i]);
    }

    try testing.expectEqual(1.5, out.quotient[0]);
    try testing.expectEqual(3.5, out.quotient[1]);
    try testing.expectEqual(0.75, out.divided[0]);
    try testing.expectEqual(1.75, out.divided[1]);
    try testing.expect(!out.equal and out.different);
    try testing.expectEqual(7, out.maximum);
    try testing.expectEqual(1, out.minimum);
    try testing.expectEqual(7, out.union_bits);
    try testing.expectEqual(1, out.common_bits);
    try testing.expectEqual(16, out.sum);
}

test "loads, padded tails, tables, byte permutations, bit masks and checked indexing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    var data: [64]u8 = undefined;

    for (&data, 0..) |*byte, i| byte.* = @truncate(43 * i + 97);

    data[16..22].* = .{ 0, 15, 16, 127, 128, 255 };

    var input = sample(&data);
    const out = try ops.execute(&arena, input);

    try testing.expectEqual(16, out.length);
    try testing.expectEqual(data[15], out.fixed);
    try testing.expectEqual(data[input.index], out.lane);

    var mask: u64 = 0;
    var prefix: u64 = 0;
    var parity: u64 = 0;
    const full: [64]u8 = out.full;

    for (data, 0..) |byte, i| {
        try testing.expectEqual(byte, full[i]);

        mask |= @as(u64, byte >> 7) << @intCast(i);
        parity ^= byte >> 7;
        prefix |= parity << @intCast(i);
    }

    try testing.expectEqual(@as(u16, @truncate(mask)), out.mask);
    try testing.expectEqual(out.mask, out.flags);
    try testing.expectEqual(mask, out.bulk);
    try testing.expectEqual(prefix, out.prefix);
    try testing.expectEqual(@as(u64, 1) << 48, out.byte_pops);

    for (0..8) |k| {
        const shift: u6 = @intCast(k * 8);
        const byte: u8 = @truncate(mask >> shift);
        const count: u8 = @truncate(out.bulk_pops >> shift);

        try testing.expectEqual(@as(u8, @popCount(byte)), count);
    }

    const low_half: [8]u8 = out.low_half;

    try testing.expectEqualSlices(u8, data[16..24], &low_half);

    const lookup: [16]u8 = out.lookup;
    const fallback: [16]u8 = out.fallback;
    const pairs: [16]u8 = out.pairs;
    const shuffled: [16]u8 = out.shuffled;

    for (0..16) |i| {
        const idx = data[16 + i];

        try testing.expectEqual(if (idx < 16) data[idx] else 0, lookup[i]);
        try testing.expectEqual(if (idx < 16) data[idx] else data[32 + i], fallback[i]);
        try testing.expectEqual(data[2 * i] +% data[2 * i + 1], pairs[i]);
        try testing.expectEqual(data[13 + i], shuffled[i]);
    }

    const wide: [32]u8 = out.wide;

    for (0..32) |i| try testing.expectEqual(data[16 + i], wide[i]);

    inline for (.{ 16, 32, 64 }) |n| {
        const padded: [n]u8 = @field(out, std.fmt.comptimePrint("padded{d}", .{n}));

        for (0..n) |i| try testing.expectEqual(if (i + 9 < n) data[64 - n + 9 + i] else 0, padded[i]);
    }

    input.index = 16;

    try testing.expectError(error.IndexOutOfBounds, ops.execute(&arena, input));
}
