const std = @import("std");
const zsimd = @import("zsimd");
const bench_config = @import("bench_config");
const default_oracle_dir = "../../../tmp/simd-toolchain-lab/oracle";

test "fast_float and dragonbox self-contained edge cases and round-trip" {
    var buf: [64]u8 = undefined;

    try std.testing.expectEqualStrings("0E0", zsimd.dragonbox.f64ToChars(0.0, &buf));
    try std.testing.expectEqualStrings("-0E0", zsimd.dragonbox.f64ToChars(-0.0, &buf));
    try std.testing.expectEqualStrings("1.5E0", zsimd.dragonbox.f64ToChars(1.5, &buf));
    try std.testing.expectEqualStrings("Infinity", zsimd.dragonbox.f64ToChars(std.math.inf(f64), &buf));
    try std.testing.expectEqualStrings("-Infinity", zsimd.dragonbox.f64ToChars(-std.math.inf(f64), &buf));
    try std.testing.expectEqualStrings("NaN", zsimd.dragonbox.f64ToChars(std.math.nan(f64), &buf));

    for ([_]f64{ 0.1, 0.2, 0.3, 1e-308, 1.7976931348623157e308, 4.9406564584124654e-324, 3.141592653589793 }) |v| {
        const s = zsimd.dragonbox.f64ToChars(v, &buf);
        const parsed = try zsimd.float_parse.parseF64(s);

        try std.testing.expectEqual(@as(u64, @bitCast(v)), @as(u64, @bitCast(parsed)));
    }
}

test "dragonbox_oracle.txt exact string parity for 6000+ f64/f32 values" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const explicit = bench_config.oracle_dir.len > 0;
    const dir = if (explicit) bench_config.oracle_dir else default_oracle_dir;
    const path = try std.fmt.allocPrint(allocator, "{s}/dragonbox_oracle.txt", .{dir});

    defer allocator.free(path);

    const data = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024)) catch |err| {
        if (!explicit and err == error.FileNotFound) return error.SkipZigTest;

        return err;
    };

    defer allocator.free(data);

    var out: [64]u8 = undefined;
    var lines = std.mem.splitScalar(u8, data, '\n');
    var count: usize = 0;

    while (lines.next()) |line| {
        if (line.len == 0) continue;

        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const width_s = it.next() orelse continue;
        const bits_s = it.next().?;
        const exp_str = it.next().?;

        if (std.mem.eql(u8, width_s, "64")) {
            const bits = try std.fmt.parseInt(u64, bits_s, 16);
            const v: f64 = @bitCast(bits);
            const got = zsimd.dragonbox.f64ToChars(v, &out);

            try std.testing.expectEqualStrings(exp_str, got);

            const back = try zsimd.float_parse.parseF64(got);

            try std.testing.expectEqual(bits, @as(u64, @bitCast(back)));
        } else {
            const bits = try std.fmt.parseInt(u32, bits_s, 16);
            const v: f32 = @bitCast(bits);
            const got = zsimd.dragonbox.f32ToChars(v, &out);

            try std.testing.expectEqualStrings(exp_str, got);

            const back = try zsimd.float_parse.parseF32(got);

            try std.testing.expectEqual(bits, @as(u32, @bitCast(back)));
        }

        count += 1;
    }

    try std.testing.expect(count >= 5000);
}

test "fast_float_oracle.txt bit-exact IEEE-754 parity for 5000+ float strings" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const explicit = bench_config.oracle_dir.len > 0;
    const dir = if (explicit) bench_config.oracle_dir else default_oracle_dir;
    const path = try std.fmt.allocPrint(allocator, "{s}/fast_float_oracle.txt", .{dir});

    defer allocator.free(path);

    const data = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024)) catch |err| {
        if (!explicit and err == error.FileNotFound) return error.SkipZigTest;

        return err;
    };

    defer allocator.free(data);

    var lines = std.mem.splitScalar(u8, data, '\n');
    var count: usize = 0;

    while (lines.next()) |line| {
        if (line.len == 0) continue;

        // Format: <ok64> <hex64> <ok32> <hex32> <input...> (input may be empty for `""` test!)
        const ok64 = line[0] == '1';
        const exp_b64 = try std.fmt.parseInt(u64, line[2..18], 16);
        const ok32 = line[19] == '1';
        const exp_b32 = try std.fmt.parseInt(u32, line[21..29], 16);
        const str = if (line.len > 30) line[30..] else "";

        if (zsimd.float_parse.parseF64(str)) |v| {
            try std.testing.expect(ok64);
            try std.testing.expectEqual(exp_b64, @as(u64, @bitCast(v)));
        } else |_| {
            try std.testing.expect(!ok64);
        }

        if (zsimd.float_parse.parseF32(str)) |v| {
            try std.testing.expect(ok32);
            try std.testing.expectEqual(exp_b32, @as(u32, @bitCast(v)));
        } else |_| {
            try std.testing.expect(!ok32);
        }

        count += 1;
    }

    try std.testing.expect(count >= 5000);
}
