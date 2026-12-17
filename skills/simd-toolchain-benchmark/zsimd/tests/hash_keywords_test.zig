const std = @import("std");
const zsimd = @import("zsimd");
const bench_config = @import("bench_config");
const default_oracle_dir = "../../../tmp/simd-toolchain-lab/oracle";

fn splitmix64(state: *u64) u64 {
    state.* +%= 0x9e3779b97f4a7c15;
    var z = state.*;
    z = (z ^ (z >> 30)) *% 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) *% 0x94d049bb133111eb;

    return z ^ (z >> 31);
}

test "SWAR keyword matcher matches baseline across all keywords and near-misses" {
    const kws = [_][]const u8{
        "import",   "export",   "from",     "type",     "enum",
        "const",    "function", "default",  "return",   "if",
        "else",     "match",    "switch",   "case",     "loop",
        "try",      "throw",    "error",    "async",    "await",
        "parallel", "as",       "true",     "false",    "null",
        "void",     "bool",     "string",   "declare",  "capability",
        "hook",     "yield",    "in",       "and",      "or",
        "u8",       "u16",      "u32",      "u64",      "i32",
        "i64",      "f32",      "f64",
    };

    var padded: [64]u8 = @splat('X');

    for (kws) |kw| {
        const expected = zsimd.keywords.matchKeywordBaseline(kw);

        try std.testing.expect(expected != null);
        try std.testing.expectEqual(expected, zsimd.keywords.matchKeywordSwar(kw));

        @memcpy(padded[0..kw.len], kw);

        try std.testing.expectEqual(expected, zsimd.keywords.matchKeywordFast8(&padded, kw.len));
    }

    const non_kws = [_][]const u8{
        "", "i", "importX", "impor", "capabilit", "capabilityx", "functions", "u128", "foo_bar", "RETURN", "Type", "in_val",
    };

    for (non_kws) |nk| {
        try std.testing.expectEqual(@as(?zsimd.keywords.Keyword, null), zsimd.keywords.matchKeywordSwar(nk));

        if (nk.len <= 16) {
            @memcpy(padded[0..nk.len], nk);
            try std.testing.expectEqual(@as(?zsimd.keywords.Keyword, null), zsimd.keywords.matchKeywordFast8(&padded, nk.len));
        }
    }
}

test "rapidhash_oracle.txt bit-exact parity across all lengths 0..65536" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const explicit = bench_config.oracle_dir.len > 0;
    const dir = if (explicit) bench_config.oracle_dir else default_oracle_dir;
    const path = try std.fmt.allocPrint(allocator, "{s}/rapidhash_oracle.txt", .{dir});

    defer allocator.free(path);

    const data = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024)) catch |err| {
        if (!explicit and err == error.FileNotFound) return error.SkipZigTest;

        return err;
    };

    defer allocator.free(data);

    const buf = try allocator.alloc(u8, 65536);

    defer allocator.free(buf);

    var rng: u64 = 0x202612170330;
    var i: usize = 0;

    while (i < buf.len) : (i += 8) {
        const v = splitmix64(&rng);

        std.mem.writeInt(u64, buf[i..][0..8], v, .little);
    }

    var lines = std.mem.splitScalar(u8, data, '\n');
    var count: usize = 0;

    while (lines.next()) |line| {
        if (line.len == 0) continue;

        var it = std.mem.tokenizeScalar(u8, line, ' ');
        const len = try std.fmt.parseInt(usize, it.next().?, 10);
        const exp_h0 = try std.fmt.parseInt(u64, it.next().?, 16);
        const exp_h1 = try std.fmt.parseInt(u64, it.next().?, 16);
        const exp_m0 = try std.fmt.parseInt(u64, it.next().?, 16);
        const exp_n0 = try std.fmt.parseInt(u64, it.next().?, 16);
        const slice = buf[0..len];

        try std.testing.expectEqual(exp_h0, zsimd.hash.rapidhash(slice));
        try std.testing.expectEqual(exp_h1, zsimd.hash.rapidhashWithSeed(slice, 0x123456789abcdef0));
        try std.testing.expectEqual(exp_m0, zsimd.hash.rapidhashMicro(slice));
        try std.testing.expectEqual(exp_n0, zsimd.hash.rapidhashNano(slice));

        count += 1;
    }

    try std.testing.expect(count >= 260);
}
