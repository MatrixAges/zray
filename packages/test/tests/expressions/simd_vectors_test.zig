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

test "simd boolMask32, little-endian loads and SHA-256 blocks" {
    // This target imports only ops_program. Exercise the same SIMD core directly.
    const runner =
        \\const std = @import("std");
        \\const testing = std.testing;
        \\const simd = @import("simd");
        \\
        \\test "boolMask32 maps lane zero to the low bit" {
        \\    var lanes: [32]bool = @splat(false);
        \\
        \\    for (&lanes, 0..) |*lane, i| {
        \\        lane.* = true;
        \\        try testing.expectEqual(@as(u32, 1) << @intCast(i), simd.boolMask32(lanes));
        \\        lane.* = false;
        \\    }
        \\
        \\    for ([_]usize{ 0, 7, 16, 31 }) |i| lanes[i] = true;
        \\
        \\    try testing.expectEqual(@as(u32, 0x80010081), simd.boolMask32(lanes));
        \\}
        \\
        \\test "unaligned reads, exact ends, short slices and out-of-range offsets" {
        \\    const data = [_]u8{ 0, 0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef };
        \\
        \\    try testing.expectEqual(@as(u32, 0x67452301), simd.loadU32Le(&data, 1));
        \\    try testing.expectEqual(@as(u32, 0xefcdab89), simd.loadU32Le(&data, 5));
        \\    try testing.expectEqual(@as(u64, 0xefcdab8967452301), simd.loadU64Le(&data, 1));
        \\
        \\    try testing.expectEqual(@as(u32, 0), simd.loadU32Le(data[1..4], 0));
        \\    try testing.expectEqual(@as(u64, 0), simd.loadU64Le(data[1..8], 0));
        \\    try testing.expectEqual(@as(u32, 0), simd.loadU32Le(&data, 6));
        \\    try testing.expectEqual(@as(u64, 0), simd.loadU64Le(&data, 2));
        \\    try testing.expectEqual(@as(u32, 0), simd.loadU32Le(&data, std.math.maxInt(u64)));
        \\    try testing.expectEqual(@as(u64, 0), simd.loadU64Le(&data, std.math.maxInt(u64)));
        \\}
        \\
        \\test "SHA-256 compresses complete blocks from an unaligned offset and ignores tails" {
        \\    const Sha256 = std.crypto.hash.sha2.Sha256;
        \\    const initial = Sha256.init(.{}).s;
        \\    var data: [3 + 65536 + 63]u8 = undefined;
        \\    for (&data, 0..) |*byte, i| byte.* = @truncate(i * 37 + i / 251);
        \\
        \\    for ([_]usize{ 64, 128, 65536 }) |len| {
        \\        for ([_]usize{ 0, 3 }) |offset| {
        \\            const end = offset + len;
        \\            var expected = Sha256.init(.{});
        \\            expected.update(data[offset..end]);
        \\
        \\            const actual: [8]u32 = simd.sha256BlocksHw(initial, data[0..end], offset);
        \\            try testing.expectEqual(expected.s, actual);
        \\
        \\            const head = simd.sha256BlocksHw(initial, data[0 .. offset + 64], offset);
        \\            const split: [8]u32 = simd.sha256BlocksHw(head, data[0 .. end + 63], offset + 64);
        \\            try testing.expectEqual(expected.s, split);
        \\        }
        \\    }
        \\
        \\    for ([_]u64{ 1, 64, std.math.maxInt(u64) }) |offset| {
        \\        const unchanged: [8]u32 = simd.sha256BlocksHw(initial, data[0..64], offset);
        \\        try testing.expectEqual(initial, unchanged);
        \\    }
        \\}
    ;

    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "runner.zig", .data = runner });

    const path = try tmp.dir.realPathFileAlloc(testing.io, "runner.zig", testing.allocator);

    defer testing.allocator.free(path);

    const root = try std.fmt.allocPrint(testing.allocator, "-Mroot={s}", .{path});

    defer testing.allocator.free(root);

    const builtin = @import("builtin");
    const backend = if (builtin.cpu.arch == .x86_64 and builtin.zig_backend != .stage2_llvm) "-fno-llvm" else "-fllvm";

    const proc = try std.process.run(testing.allocator, testing.io, .{
        .argv = &.{ "zig", "test", backend, "--dep", "simd", root, "-Msimd=../std/src/simd_core.zig" },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer testing.allocator.free(proc.stdout);
    defer testing.allocator.free(proc.stderr);

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("{s}\n{s}\n", .{ proc.stdout, proc.stderr });

        return error.ChildProcessFailed;
    }
}

fn findZxcBin(allocator: std.mem.Allocator) ![]const u8 {
    for ([_][]const u8{ "../../zig-out/bin/zxc", "../cli/zig-out/bin/zxc" }) |candidate| {
        if (std.Io.Dir.cwd().access(testing.io, candidate, .{})) |_| {
            return std.Io.Dir.cwd().realPathFileAlloc(testing.io, candidate, allocator);
        } else |_| {}
    }

    return error.ZxcBinaryNotFound;
}

fn compileWithZxc(
    allocator: std.mem.Allocator,
    tmp_dir: std.Io.Dir,
    zx_name: []const u8,
    zx_source: []const u8,
) ![]u8 {
    var scratch_arena = std.heap.ArenaAllocator.init(allocator);

    defer scratch_arena.deinit();

    const scratch = scratch_arena.allocator();
    const zxc_bin = try findZxcBin(scratch);

    try tmp_dir.writeFile(testing.io, .{ .sub_path = zx_name, .data = zx_source });

    const dir_path = try tmp_dir.realPathFileAlloc(testing.io, ".", scratch);
    const src_path = try std.fs.path.join(scratch, &.{ dir_path, zx_name });
    const out_path = try std.fs.path.join(scratch, &.{ dir_path, "gen.zig" });

    const proc = try std.process.run(scratch, testing.io, .{
        .argv = &.{ zxc_bin, "--no-cache", "--out", out_path, src_path },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    if (proc.term != .exited or proc.term.exited != 0) {
        std.debug.print("zxc compile failed:\n{s}\n{s}\n", .{ proc.stdout, proc.stderr });

        return error.ZxcCompileFailed;
    }

    return tmp_dir.readFileAlloc(testing.io, "gen.zig", allocator, .limited(4 * 1024 * 1024));
}

fn runInReleaseModes(tmp_dir: std.Io.Dir, allocator: std.mem.Allocator, runner_source: []const u8) !void {
    try tmp_dir.writeFile(testing.io, .{ .sub_path = "runner.zig", .data = runner_source });

    const dir_path = try tmp_dir.realPathFileAlloc(testing.io, ".", allocator);

    defer allocator.free(dir_path);

    for ([_][]const u8{ "-OReleaseSafe", "-OReleaseFast" }) |opt_flag| {
        const proc = try std.process.run(allocator, testing.io, .{
            .cwd = .{ .path = dir_path },
            .argv = &.{ "zig", "test", opt_flag, "-fllvm", "runner.zig" },
            .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
        });

        defer allocator.free(proc.stdout);
        defer allocator.free(proc.stderr);

        if (proc.term != .exited or proc.term.exited != 0) {
            std.debug.print("runner failed ({s}):\n{s}\n{s}\n", .{ opt_flag, proc.stdout, proc.stderr });

            return error.ChildProcessFailed;
        }
    }
}

test "iteration reduction: vec_sum_i64 min(n, words.length) vectorizes and matches ReleaseSafe and ReleaseFast" {
    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    const zx_source =
        \\export type Input = { words: i64[], n: u64 }
        \\
        \\export type Output = i64
        \\
        \\export default function (in: Input): Output {
        \\    const lim = in.n < in.words.length ? in.n : in.words.length
        \\    const zero: i64 = 0
        \\
        \\    return loop({ i: 0, s: zero }, {
        \\        while: s => s.i < lim,
        \\        next: s => {
        \\            s.s = s.s +% in.words[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.s
        \\    })
        \\}
    ;

    const code = try compileWithZxc(testing.allocator, tmp.dir, "vec_sum.zx", zx_source);

    defer testing.allocator.free(code);

    try testing.expect(std.mem.indexOf(u8, code, "@Vector(2, i64)") != null);
    try testing.expect(std.mem.indexOf(u8, code, "@reduce(.Add") != null);
    try testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
    try runInReleaseModes(tmp.dir, testing.allocator,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "vec_sum_i64 matches wrapping scalar sum across lengths and limits" {
        \\    var words: [1025]i64 = undefined;
        \\    for (&words, 0..) |*w, i| {
        \\        w.* = switch (i % 4) {
        \\            0 => std.math.maxInt(i64) - @as(i64, @intCast(i)),
        \\            1 => std.math.minInt(i64) + @as(i64, @intCast(i)),
        \\            2 => -@as(i64, @intCast(i * 17 + 3)),
        \\            else => @as(i64, @intCast(i * 31 + 5)),
        \\        };
        \\    }
        \\
        \\    const lengths = [_]usize{ 0, 1, 7, 8, 9, 15, 16, 17, 63, 64, 65, 1025 };
        \\    for (lengths) |len| {
        \\        const slice = words[0..len];
        \\        const limits = [_]u64{ 0, 1, 7, 8, 9, len / 2, len, len + 7, std.math.maxInt(u64) };
        \\        for (limits) |n| {
        \\            const lim = @min(n, slice.len);
        \\            var expected: i64 = 0;
        \\            for (slice[0..lim]) |w| expected +%= w;
        \\            const actual = try gen.executeIn(std.testing.allocator, .{ .words = slice, .n = n });
        \\            try std.testing.expectEqual(expected, actual);
        \\        }
        \\    }
        \\}
    );
}

test "iteration reduction: bitset_and elementwise write and popcount vectorize and match ReleaseSafe and ReleaseFast" {
    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    const zx_source =
        \\export type Input = { a: u64[], b: u64[] }
        \\
        \\export type Output = { words: u64[], ones: u64 }
        \\
        \\export default function (in: Input): Output {
        \\    const n = in.a.length < in.b.length ? in.a.length : in.b.length
        \\    const zero: u64 = 0
        \\    const out: u64[] = Array.filled(n, zero)
        \\
        \\    const words = loop({ i: 0, out }, {
        \\        while: s => s.i < n,
        \\        next: s => {
        \\            s.out[s.i] = in.a[s.i] & in.b[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const ones = loop({ i: 0, ones: zero }, {
        \\        while: s => s.i < n,
        \\        next: s => {
        \\            s.ones += words[s.i].ones_count
        \\            s.i += 1
        \\        },
        \\        return: s => s.ones
        \\    })
        \\
        \\    return { words, ones }
        \\}
    ;

    const code = try compileWithZxc(testing.allocator, tmp.dir, "bitset_and.zx", zx_source);

    defer testing.allocator.free(code);

    try testing.expect(std.mem.indexOf(u8, code, "@Vector(2, u64)") != null);
    try testing.expect(std.mem.indexOf(u8, code, "@popCount(") != null);
    try testing.expect(std.mem.indexOf(u8, code, "@reduce(.Add") != null);
    try testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
    try runInReleaseModes(tmp.dir, testing.allocator,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "bitset_and matches elementwise and + popcount across mismatched lengths" {
        \\    var a: [257]u64 = undefined;
        \\    var b: [257]u64 = undefined;
        \\    for (&a, &b, 0..) |*av, *bv, i| {
        \\        av.* = (@as(u64, i) *% 0x9e3779b97f4a7c15) ^ 0xf0f0f0f00f0f0f0f;
        \\        bv.* = (@as(u64, i + 1) *% 0xbf58476d1ce4e5b9) ^ 0xaaaaaaaaaaaaaaaa;
        \\    }
        \\
        \\    const lens = [_]usize{ 0, 1, 7, 8, 9, 15, 16, 17, 63, 64, 65, 257 };
        \\    for (lens) |la| {
        \\        for (lens) |lb| {
        \\            var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\            defer arena.deinit();
        \\
        \\            const out = try gen.executeIn(arena.allocator(), .{ .a = a[0..la], .b = b[0..lb] });
        \\            const n = @min(la, lb);
        \\            try std.testing.expectEqual(n, out.words.len);
        \\
        \\            var expected_ones: u64 = 0;
        \\            for (0..n) |i| {
        \\                const w = a[i] & b[i];
        \\                try std.testing.expectEqual(w, out.words[i]);
        \\                expected_ones += @popCount(w);
        \\            }
        \\            try std.testing.expectEqual(expected_ones, out.ones);
        \\        }
        \\    }
        \\}
    );
}

test "iteration reduction: popcount overflow guard and elementwise operators in ReleaseSafe and ReleaseFast" {
    var tmp = testing.tmpDir(.{});

    defer tmp.cleanup();

    const zx_source =
        \\export type Input = {
        \\    words: u64[],
        \\    rhs: u64[],
        \\    u32_a: u32[],
        \\    u32_b: u32[],
        \\    init_ones: u64
        \\}
        \\
        \\export type Output = {
        \\    checked_pop: u64,
        \\    wrap_pop: u64,
        \\    or_words: u64[],
        \\    xor_words: u64[],
        \\    add_u32: u32[],
        \\    sub_u32: u32[],
        \\    mul_u32: u32[]
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const n = in.words.length < in.rhs.length ? in.words.length : in.rhs.length
        \\    const m = in.u32_a.length < in.u32_b.length ? in.u32_a.length : in.u32_b.length
        \\    const zero64: u64 = 0
        \\    const zero32: u32 = 0
        \\
        \\    const checked_pop = loop({ i: 0, ones: in.init_ones }, {
        \\        while: s => s.i < in.words.length,
        \\        next: s => {
        \\            s.ones += in.words[s.i].ones_count
        \\            s.i += 1
        \\        },
        \\        return: s => s.ones
        \\    })
        \\
        \\    const wrap_pop = loop({ i: 0, ones: in.init_ones }, {
        \\        while: s => s.i < in.words.length,
        \\        next: s => {
        \\            s.ones = s.ones +% in.words[s.i].ones_count
        \\            s.i += 1
        \\        },
        \\        return: s => s.ones
        \\    })
        \\
        \\    const or_buf: u64[] = Array.filled(n, zero64)
        \\
        \\    const or_words = loop({ i: 0, out: or_buf }, {
        \\        while: s => s.i < n,
        \\        next: s => {
        \\            s.out[s.i] = in.words[s.i] | in.rhs[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const xor_buf: u64[] = Array.filled(n, zero64)
        \\
        \\    const xor_words = loop({ i: 0, out: xor_buf }, {
        \\        while: s => s.i < n,
        \\        next: s => {
        \\            s.out[s.i] = in.words[s.i] ^ in.rhs[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const add_buf: u32[] = Array.filled(m, zero32)
        \\
        \\    const add_u32 = loop({ i: 0, out: add_buf }, {
        \\        while: s => s.i < m,
        \\        next: s => {
        \\            s.out[s.i] = in.u32_a[s.i] +% in.u32_b[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const sub_buf: u32[] = Array.filled(m, zero32)
        \\
        \\    const sub_u32 = loop({ i: 0, out: sub_buf }, {
        \\        while: s => s.i < m,
        \\        next: s => {
        \\            s.out[s.i] = in.u32_a[s.i] -% in.u32_b[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    const mul_buf: u32[] = Array.filled(m, zero32)
        \\
        \\    const mul_u32 = loop({ i: 0, out: mul_buf }, {
        \\        while: s => s.i < m,
        \\        next: s => {
        \\            s.out[s.i] = in.u32_a[s.i] *% in.u32_b[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    return {
        \\        checked_pop,
        \\        wrap_pop,
        \\        or_words,
        \\        xor_words,
        \\        add_u32,
        \\        sub_u32,
        \\        mul_u32
        \\    }
        \\}
    ;

    const code = try compileWithZxc(testing.allocator, tmp.dir, "ops_popcount.zx", zx_source);

    defer testing.allocator.free(code);

    try testing.expect(std.mem.indexOf(u8, code, "@Vector(2, u64)") != null);
    try testing.expect(std.mem.indexOf(u8, code, "@Vector(4, u32)") != null);
    try testing.expect(std.mem.indexOf(u8, code, "@popCount(") != null);
    try testing.expect(std.mem.indexOf(u8, code, "@reduce(.Add") != null);
    try testing.expect(std.mem.indexOf(u8, code, "18446744073709551615") != null);
    try testing.expect(std.mem.indexOf(u8, code, "/64") != null);
    try runInReleaseModes(tmp.dir, testing.allocator,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "popcount overflow guard boundaries and elementwise ops" {
        \\    var ones_words: [19]u64 = undefined;
        \\    var rhs: [19]u64 = undefined;
        \\    var zero_words: [19]u64 = @splat(0);
        \\    var u32_a: [19]u32 = undefined;
        \\    var u32_b: [19]u32 = undefined;
        \\    for (0..19) |i| {
        \\        ones_words[i] = std.math.maxInt(u64);
        \\        rhs[i] = @as(u64, i) *% 0x123456789abcdef1;
        \\        u32_a[i] = @as(u32, @truncate(i * 1000003 + 7));
        \\        u32_b[i] = @as(u32, @truncate(i * 2000003 + 11));
        \\    }
        \\
        \\    // Case 1: exact boundary where sum <= maxInt(u64) - n * 64 holds with all-1s words.
        \\    {
        \\        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\        defer arena.deinit();
        \\        const init_ones = std.math.maxInt(u64) - ones_words.len * 64;
        \\        const out = try gen.executeIn(arena.allocator(), .{
        \\            .words = &ones_words,
        \\            .rhs = &rhs,
        \\            .u32_a = &u32_a,
        \\            .u32_b = &u32_b,
        \\            .init_ones = init_ones,
        \\        });
        \\        try std.testing.expectEqual(std.math.maxInt(u64), out.checked_pop);
        \\        try std.testing.expectEqual(std.math.maxInt(u64), out.wrap_pop);
        \\        for (0..19) |i| {
        \\            try std.testing.expectEqual(ones_words[i] | rhs[i], out.or_words[i]);
        \\            try std.testing.expectEqual(ones_words[i] ^ rhs[i], out.xor_words[i]);
        \\            try std.testing.expectEqual(u32_a[i] +% u32_b[i], out.add_u32[i]);
        \\            try std.testing.expectEqual(u32_a[i] -% u32_b[i], out.sub_u32[i]);
        \\            try std.testing.expectEqual(u32_a[i] *% u32_b[i], out.mul_u32[i]);
        \\        }
        \\    }
        \\
        \\    // Case 2: init_ones near maxInt(u64) so guard skips vector loop and scalar loop succeeds on zero words.
        \\    {
        \\        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\        defer arena.deinit();
        \\        const init_ones = std.math.maxInt(u64) - 1;
        \\        const out = try gen.executeIn(arena.allocator(), .{
        \\            .words = &zero_words,
        \\            .rhs = &rhs,
        \\            .u32_a = &u32_a,
        \\            .u32_b = &u32_b,
        \\            .init_ones = init_ones,
        \\        });
        \\        try std.testing.expectEqual(init_ones, out.checked_pop);
        \\        try std.testing.expectEqual(init_ones, out.wrap_pop);
        \\    }
        \\
        \\    // Case 3: init_ones = maxInt(u64) - n * 64 + 1 with sparse words (total fits, guard falls back safely).
        \\    {
        \\        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\        defer arena.deinit();
        \\        zero_words[18] = 0b1011;
        \\        const init_ones = std.math.maxInt(u64) - zero_words.len * 64 + 1;
        \\        const out = try gen.executeIn(arena.allocator(), .{
        \\            .words = &zero_words,
        \\            .rhs = &rhs,
        \\            .u32_a = &u32_a,
        \\            .u32_b = &u32_b,
        \\            .init_ones = init_ones,
        \\        });
        \\        try std.testing.expectEqual(init_ones +% 3, out.checked_pop);
        \\        try std.testing.expectEqual(init_ones +% 3, out.wrap_pop);
        \\    }
        \\}
    );
}
