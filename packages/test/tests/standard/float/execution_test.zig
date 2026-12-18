const std = @import("std");
const program = @import("program");
const allocation_testing = @import("allocation_testing");
const testing = std.testing;
const Arena = std.heap.ArenaAllocator;
const dragonbox_oracle_path = "../../tmp/simd-toolchain-lab/oracle/dragonbox_oracle.txt";
const fast_float_oracle_path = "../../tmp/simd-toolchain-lab/oracle/fast_float_oracle.txt";

const Input = struct {
    bytes: []const u8 = "",
    bits64: u64 = 0,
    bits32: u32 = 0,
};

const DragonboxGolden = struct {
    width: u8,
    bits64: u64 = 0,
    bits32: u32 = 0,
    expected: []const u8,
};

const FastFloatGolden = struct {
    ok64: bool,
    bits64: u64,
    ok32: bool,
    bits32: u32,
    input: []const u8,
};

const dragonbox_golden = [_]DragonboxGolden{
    .{ .width = 64, .bits64 = 0x0000000000000000, .expected = "0E0" },
    .{ .width = 64, .bits64 = 0x8000000000000000, .expected = "-0E0" },
    .{ .width = 64, .bits64 = 0x0000000000000001, .expected = "5E-324" },
    .{ .width = 64, .bits64 = 0x8000000000000001, .expected = "-5E-324" },
    .{ .width = 64, .bits64 = 0x000fffffffffffff, .expected = "2.225073858507201E-308" },
    .{ .width = 64, .bits64 = 0x0010000000000000, .expected = "2.2250738585072014E-308" },
    .{ .width = 64, .bits64 = 0x3ff0000000000000, .expected = "1E0" },
    .{ .width = 64, .bits64 = 0xbff0000000000000, .expected = "-1E0" },
    .{ .width = 64, .bits64 = 0x3fd5555555555555, .expected = "3.333333333333333E-1" },
    .{ .width = 64, .bits64 = 0x400921fb54442d18, .expected = "3.141592653589793E0" },
    .{ .width = 64, .bits64 = 0x4024000000000000, .expected = "1E1" },
    .{ .width = 64, .bits64 = 0x412e848000000000, .expected = "1E6" },
    .{ .width = 64, .bits64 = 0x444b1ae4d6e2ef50, .expected = "1E21" },
    .{ .width = 64, .bits64 = 0x4480000000000000, .expected = "9.44473296573929E21" },
    .{ .width = 64, .bits64 = 0x7fefffffffffffff, .expected = "1.7976931348623157E308" },
    .{ .width = 64, .bits64 = 0xffefffffffffffff, .expected = "-1.7976931348623157E308" },
    .{ .width = 64, .bits64 = 0x3ddb7cdfd9d7bdbb, .expected = "1E-10" },
    .{ .width = 64, .bits64 = 0x4341c37937e08000, .expected = "1E16" },
    .{ .width = 64, .bits64 = 0x4000000000000001, .expected = "2.0000000000000004E0" },
    .{ .width = 64, .bits64 = 0x3fffffffffffffff, .expected = "1.9999999999999998E0" },
    .{ .width = 32, .bits32 = 0x00000000, .expected = "0E0" },
    .{ .width = 32, .bits32 = 0x80000000, .expected = "-0E0" },
    .{ .width = 32, .bits32 = 0x00000001, .expected = "1E-45" },
    .{ .width = 32, .bits32 = 0x007fffff, .expected = "1.1754942E-38" },
    .{ .width = 32, .bits32 = 0x00800000, .expected = "1.1754944E-38" },
    .{ .width = 32, .bits32 = 0x3f800000, .expected = "1E0" },
    .{ .width = 32, .bits32 = 0xbf800000, .expected = "-1E0" },
    .{ .width = 32, .bits32 = 0x40490fdb, .expected = "3.1415927E0" },
    .{ .width = 32, .bits32 = 0x7f7fffff, .expected = "3.4028235E38" },
    .{ .width = 32, .bits32 = 0xff7fffff, .expected = "-3.4028235E38" },
    .{ .width = 32, .bits32 = 0x4b18967f, .expected = "9.999999E6" },
    .{ .width = 32, .bits32 = 0x4b189680, .expected = "1E7" },
    .{ .width = 32, .bits32 = 0x3eaaaaab, .expected = "3.3333334E-1" },
};

const fast_float_golden = [_]FastFloatGolden{
    .{ .ok64 = true, .bits64 = 0x0000000000000000, .ok32 = true, .bits32 = 0x00000000, .input = "0" },
    .{ .ok64 = true, .bits64 = 0x8000000000000000, .ok32 = true, .bits32 = 0x80000000, .input = "-0" },
    .{ .ok64 = true, .bits64 = 0x0000000000000000, .ok32 = true, .bits32 = 0x00000000, .input = "0.0" },
    .{ .ok64 = true, .bits64 = 0x8000000000000000, .ok32 = true, .bits32 = 0x80000000, .input = "-0.0" },
    .{ .ok64 = true, .bits64 = 0x3ff0000000000000, .ok32 = true, .bits32 = 0x3f800000, .input = "1" },
    .{ .ok64 = true, .bits64 = 0xbff0000000000000, .ok32 = true, .bits32 = 0xbf800000, .input = "-1" },
    .{ .ok64 = true, .bits64 = 0x400921fb54442d18, .ok32 = true, .bits32 = 0x40490fdb, .input = "3.141592653589793" },
    .{ .ok64 = true, .bits64 = 0x0000000000000002, .ok32 = false, .bits32 = 0x00000000, .input = "1e-323" },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "2.4703282292062327e-324" },
    .{ .ok64 = true, .bits64 = 0x0000000000000001, .ok32 = false, .bits32 = 0x00000000, .input = "4.9406564584124654e-324" },
    .{ .ok64 = true, .bits64 = 0x000fffffffffffff, .ok32 = false, .bits32 = 0x00000000, .input = "2.225073858507201e-308" },
    .{ .ok64 = true, .bits64 = 0x0010000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "2.2250738585072014e-308" },
    .{ .ok64 = true, .bits64 = 0x7fefffffffffffff, .ok32 = false, .bits32 = 0x00000000, .input = "1.7976931348623157e308" },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "1.7976931348623159e308" },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "1e400" },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "-1e400" },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "1e-400" },
    .{ .ok64 = true, .bits64 = 0x4340000000000000, .ok32 = true, .bits32 = 0x5a000000, .input = "9007199254740992" },
    .{ .ok64 = true, .bits64 = 0x4340000000000000, .ok32 = true, .bits32 = 0x5a000000, .input = "9007199254740993" },
    .{ .ok64 = true, .bits64 = 0x4340000000000001, .ok32 = true, .bits32 = 0x5a000000, .input = "9007199254740994" },
    .{ .ok64 = true, .bits64 = 0x43f0000000000000, .ok32 = true, .bits32 = 0x5f800000, .input = "18446744073709551616" },
    .{ .ok64 = true, .bits64 = 0x3bc79ca10c924223, .ok32 = true, .bits32 = 0x1e3ce508, .input = "0.00000000000000000001" },
    .{ .ok64 = true, .bits64 = 0x41d26580b487e6b7, .ok32 = true, .bits32 = 0x4e932c06, .input = "123456789012345678901234567890.12345e-20" },
    .{ .ok64 = true, .bits64 = 0x3fe0000000000000, .ok32 = true, .bits32 = 0x3f000000, .input = ".5" },
    .{ .ok64 = true, .bits64 = 0x3ff0000000000000, .ok32 = true, .bits32 = 0x3f800000, .input = "1." },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "" },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "-" },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "+" },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "abc" },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "1e" },
    .{ .ok64 = false, .bits64 = 0x0000000000000000, .ok32 = false, .bits32 = 0x00000000, .input = "1.2.3" },
    .{ .ok64 = true, .bits64 = 0x36c03788123218cf, .ok32 = true, .bits32 = 0x00000004, .input = "5.681186283480367E-45" },
    .{ .ok64 = true, .bits64 = 0x38243db2b742f394, .ok32 = true, .bits32 = 0x0121ed96, .input = "2.974148854794214E-38" },
};

fn run(arena: *Arena, op: []const u8, in: Input) !program.Output {
    const raw = try program.execute(arena, .{
        .op = op,
        .bytes = in.bytes,
        .bits64 = in.bits64,
        .bits32 = in.bits32,
    });

    return if (@typeInfo(@TypeOf(raw)) == .pointer) raw.* else raw;
}

fn checkFormatAllocations(allocator: std.mem.Allocator) !void {
    var arena = Arena.init(allocator);

    defer arena.deinit();

    const bits64: u64 = @bitCast(@as(f64, -123.4567890123456));
    const bits32: u32 = @bitCast(@as(f32, 3.1415927));
    const f64_out = try run(&arena, "format64", .{ .bits64 = bits64 });
    const f32_out = try run(&arena, "format32", .{ .bits32 = bits32 });
    const a64_out = try run(&arena, "append64", .{ .bits64 = bits64 });
    const a32_out = try run(&arena, "append32", .{ .bits32 = bits32 });

    try testing.expect(f64_out.ok and f64_out.text.len > 0);
    try testing.expect(f32_out.ok and f32_out.text.len > 0);
    try testing.expect(a64_out.ok and std.mem.startsWith(u8, a64_out.text, "prefix:"));
    try testing.expect(a32_out.ok and std.mem.startsWith(u8, a32_out.text, "prefix:"));
}

test "std:float/codec edge cases, round-trips and invalid inputs" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    const Special64 = struct { f64, []const u8 };

    for ([_]Special64{
        .{ 0.0, "0E0" },
        .{ -0.0, "-0E0" },
        .{ 1.5, "1.5E0" },
        .{ std.math.inf(f64), "Infinity" },
        .{ -std.math.inf(f64), "-Infinity" },
        .{ std.math.nan(f64), "NaN" },
    }) |case| {
        const val, const expected = case;
        const bits: u64 = @bitCast(val);
        const formatted = try run(&arena, "format64", .{ .bits64 = bits });
        const appended = try run(&arena, "append64", .{ .bits64 = bits });

        try testing.expect(formatted.ok);
        try testing.expectEqualStrings(expected, formatted.text);
        try testing.expect(appended.ok);
        try testing.expect(std.mem.startsWith(u8, appended.text, "prefix:"));
        try testing.expectEqualStrings(expected, appended.text["prefix:".len..]);
    }

    const Special32 = struct { f32, []const u8 };

    for ([_]Special32{
        .{ 0.0, "0E0" },
        .{ -0.0, "-0E0" },
        .{ 1.5, "1.5E0" },
        .{ std.math.inf(f32), "Infinity" },
        .{ -std.math.inf(f32), "-Infinity" },
        .{ std.math.nan(f32), "NaN" },
    }) |case| {
        const val, const expected = case;
        const bits: u32 = @bitCast(val);
        const formatted = try run(&arena, "format32", .{ .bits32 = bits });
        const appended = try run(&arena, "append32", .{ .bits32 = bits });

        try testing.expect(formatted.ok);
        try testing.expectEqualStrings(expected, formatted.text);
        try testing.expect(appended.ok);
        try testing.expect(std.mem.startsWith(u8, appended.text, "prefix:"));
        try testing.expectEqualStrings(expected, appended.text["prefix:".len..]);
    }

    for ([_]f64{ 0.1, 0.2, 0.3, 1e-308, 1.7976931348623157e308, 4.9406564584124654e-324, 3.141592653589793 }) |val| {
        const bits: u64 = @bitCast(val);
        const formatted = try run(&arena, "format64", .{ .bits64 = bits });
        const parsed = try run(&arena, "parse64", .{ .bytes = formatted.text });

        try testing.expect(parsed.ok);
        try testing.expectEqual(bits, parsed.bits64);
    }

    for ([_]f32{ 0.1, 0.2, 0.3, 1.1754942e-38, 3.4028235e38, 1e-45, 3.1415927 }) |val| {
        const bits: u32 = @bitCast(val);
        const formatted = try run(&arena, "format32", .{ .bits32 = bits });
        const parsed = try run(&arena, "parse32", .{ .bytes = formatted.text });

        try testing.expect(parsed.ok);
        try testing.expectEqual(bits, parsed.bits32);
    }

    for ([_][]const u8{ "", "NaN", "1e400", "1e-400", "-", "+", "abc", "1e", "1.2.3" }) |bad| {
        const r64 = try run(&arena, "parse64", .{ .bytes = bad });
        const r32 = try run(&arena, "parse32", .{ .bytes = bad });

        try testing.expect(!r64.ok);
        try testing.expect(!r32.ok);
    }
}

test "std:float/codec parse performs zero allocations and format handles allocation failures" {
    var arena = Arena.init(testing.failing_allocator);

    defer arena.deinit();

    for ([_][]const u8{ "0.1", "-123.4567890123456", "1.7976931348623157e308", "1e400", "" }) |sample| {
        _ = try run(&arena, "parse64", .{ .bytes = sample });
        _ = try run(&arena, "parse32", .{ .bytes = sample });
    }

    try allocation_testing.checkAllAllocationFailures(testing.allocator, checkFormatAllocations, .{});
}

test "std:float/codec matches embedded dragonbox and fast_float golden vectors" {
    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    for (dragonbox_golden) |vec| {
        _ = arena.reset(.retain_capacity);

        if (vec.width == 64) {
            const formatted = try run(&arena, "format64", .{ .bits64 = vec.bits64 });
            const appended = try run(&arena, "append64", .{ .bits64 = vec.bits64 });
            const parsed = try run(&arena, "parse64", .{ .bytes = formatted.text });

            try testing.expect(formatted.ok);
            try testing.expectEqualStrings(vec.expected, formatted.text);
            try testing.expectEqualStrings(vec.expected, appended.text["prefix:".len..]);
            try testing.expect(parsed.ok);
            try testing.expectEqual(vec.bits64, parsed.bits64);
        } else {
            const formatted = try run(&arena, "format32", .{ .bits32 = vec.bits32 });
            const appended = try run(&arena, "append32", .{ .bits32 = vec.bits32 });
            const parsed = try run(&arena, "parse32", .{ .bytes = formatted.text });

            try testing.expect(formatted.ok);
            try testing.expectEqualStrings(vec.expected, formatted.text);
            try testing.expectEqualStrings(vec.expected, appended.text["prefix:".len..]);
            try testing.expect(parsed.ok);
            try testing.expectEqual(vec.bits32, parsed.bits32);
        }
    }

    for (fast_float_golden) |vec| {
        const r64 = try run(&arena, "parse64", .{ .bytes = vec.input });

        try testing.expectEqual(vec.ok64, r64.ok);

        if (vec.ok64) {
            try testing.expectEqual(vec.bits64, r64.bits64);
        }

        const r32 = try run(&arena, "parse32", .{ .bytes = vec.input });

        try testing.expectEqual(vec.ok32, r32.ok);

        if (vec.ok32) {
            try testing.expectEqual(vec.bits32, r32.bits32);
        }
    }
}

test "std:float/codec exact parity across full dragonbox_oracle.txt when present" {
    const data = std.Io.Dir.cwd().readFileAlloc(testing.io, dragonbox_oracle_path, testing.allocator, .limited(4 * 1024 * 1024)) catch |err| {
        if (err == error.FileNotFound) return;

        return err;
    };

    defer testing.allocator.free(data);

    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    var lines = std.mem.splitScalar(u8, data, '\n');
    var count: usize = 0;

    while (lines.next()) |line| {
        if (line.len == 0) continue;

        _ = arena.reset(.retain_capacity);

        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const width_s = it.next() orelse continue;
        const bits_s = it.next().?;
        const exp_str = it.next().?;

        if (std.mem.eql(u8, width_s, "64")) {
            const bits = try std.fmt.parseInt(u64, bits_s, 16);
            const formatted = try run(&arena, "format64", .{ .bits64 = bits });
            const back = try run(&arena, "parse64", .{ .bytes = formatted.text });

            try testing.expect(formatted.ok);
            try testing.expectEqualStrings(exp_str, formatted.text);
            try testing.expect(back.ok);
            try testing.expectEqual(bits, back.bits64);
        } else {
            const bits = try std.fmt.parseInt(u32, bits_s, 16);
            const formatted = try run(&arena, "format32", .{ .bits32 = bits });
            const back = try run(&arena, "parse32", .{ .bytes = formatted.text });

            try testing.expect(formatted.ok);
            try testing.expectEqualStrings(exp_str, formatted.text);
            try testing.expect(back.ok);
            try testing.expectEqual(bits, back.bits32);
        }

        count += 1;
    }

    try testing.expect(count >= 6000);
}

test "std:float/codec bit-exact parity across full fast_float_oracle.txt when present" {
    const data = std.Io.Dir.cwd().readFileAlloc(testing.io, fast_float_oracle_path, testing.allocator, .limited(4 * 1024 * 1024)) catch |err| {
        if (err == error.FileNotFound) return;

        return err;
    };

    defer testing.allocator.free(data);

    var arena = Arena.init(testing.allocator);

    defer arena.deinit();

    var lines = std.mem.splitScalar(u8, data, '\n');
    var count: usize = 0;

    while (lines.next()) |line| {
        if (line.len == 0) continue;

        const ok64 = line[0] == '1';
        const exp_b64 = try std.fmt.parseInt(u64, line[2..18], 16);
        const ok32 = line[19] == '1';
        const exp_b32 = try std.fmt.parseInt(u32, line[21..29], 16);
        const str = if (line.len > 30) line[30..] else "";
        const r64 = try run(&arena, "parse64", .{ .bytes = str });

        try testing.expectEqual(ok64, r64.ok);

        if (ok64) {
            try testing.expectEqual(exp_b64, r64.bits64);
        }

        const r32 = try run(&arena, "parse32", .{ .bytes = str });

        try testing.expectEqual(ok32, r32.ok);

        if (ok32) {
            try testing.expectEqual(exp_b32, r32.bits32);
        }

        count += 1;
    }

    try testing.expect(count >= 5000);
}
