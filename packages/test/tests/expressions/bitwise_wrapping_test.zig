const std = @import("std");
const ops = @import("ops_program");
const testing = std.testing;

const sample: ops.Input = .{
    .text = "x12345678",
    .offset = 1,
    .bits = 0x8000000000000000,
    .small = 35,
    .medium = 17,
    .large = 70,
    .x_u8 = 250,
    .y_u8 = 10,
    .x_u16 = 65535,
    .y_u16 = 3,
    .x_u32 = 0xffffffff,
    .y_u32 = 2,
    .x_u64 = std.math.maxInt(u64),
    .y_u64 = 1,
    .x_i32 = std.math.minInt(i32),
    .y_i32 = 1,
    .x_i64 = -1,
    .y_i64 = 3,
};

fn check(input: ops.Input, folded: bool) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);

    defer arena.deinit();

    const out = try ops.execute(&arena, input);

    inline for (.{ u8, u16, u32, u64, i32, i64 }) |T| {
        const name = @typeName(T);
        const a = @field(input, "x_" ++ name);
        const b = @field(input, "y_" ++ name);

        const count: u64 = switch (T) {
            u16, i32 => input.medium,
            u64 => input.large,
            else => input.small,
        };

        const shift: std.math.Log2Int(T) = @truncate(count);

        const expected = [_]T{
            a & b, a | b, a ^ b, ~a, a << shift, a >> shift,
            a +% b, a -% b, a *% b, a -| b,
        };

        try testing.expectEqualSlices(T, &expected, @field(out, "runtime_" ++ name));
        if (folded) try testing.expectEqualSlices(T, &expected, @field(out, "folded_" ++ name));

        if (@typeInfo(T).int.signedness == .unsigned) {
            try testing.expectEqual(@bitReverse(a), @field(out, "reverse_" ++ name));
        }
    }

    var x = input.x_u64;

    for (0..2) |_| {
        x &= 65535;
        x |= 128;
        x ^= 85;
        x <<= @truncate(input.small);
        x >>= @truncate(input.medium);
        x +%= 17;
        x -%= 3;
        x *%= 7;
        x -|= 2;
    }

    const product = @as(u128, input.x_u64) * input.y_u64;

    try testing.expectEqualSlices(u8, &.{ 254, 0, 0 }, out.byte_edges);
    try testing.expectEqual(1, out.square_max);
    try testing.expectEqual(-4, out.arithmetic);
    try testing.expectEqual(std.math.maxInt(i32), out.ceiling);
    try testing.expect(out.nested);
    try testing.expectEqual(x, out.updates);
    try testing.expectEqual(@as(u64, @truncate(product)), out.lo);
    try testing.expectEqual(@as(u64, @truncate(product >> 64)), out.hi);
    try testing.expectEqual(input.bits, @as(u64, @bitCast(out.number)));

    inline for (.{ u32, u64 }) |T| {
        const width = @sizeOf(T);

        const expected = if (input.offset <= input.text.len -| width and input.text.len >= width)
            std.mem.readInt(T, input.text[input.offset..][0..width], .little)

        else
            0;

        try testing.expectEqual(expected, if (T == u32) out.word else out.long);
    }
}

test "folded constants and runtime operations match Zig at every integer width" {
    try check(sample, true);

    var input = sample;

    input.x_u8 = 3;
    input.y_u8 = 5;
    input.x_i32 = -8;
    input.medium = 1;
    input.x_u64 = std.math.maxInt(u64);
    input.y_u64 = std.math.maxInt(u64);
    input.offset = 5;
    input.bits = 0x3ff0000000000000;

    try check(input, false);

    input.x_u8 = 16;
    input.y_u8 = 16;
    input.x_i32 = std.math.maxInt(i32);
    input.y_i32 = -5;
    input.text = "abc";
    input.offset = 0;

    try check(input, false);

    input.x_u8 = 3;
    input.y_u8 = 10;
    input.x_i32 = 0;
    input.offset = 10;

    try check(input, false);

    input.x_i32 = 5;
    input.x_u64 = 0x0123456789abcdef;
    input.x_u16 = 0x1234;
    input.x_u32 = 0x01234567;

    try check(input, false);
}
