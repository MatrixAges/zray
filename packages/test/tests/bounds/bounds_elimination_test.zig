const std = @import("std");
const compiler = @import("compiler");

fn compileZx(allocator: std.mem.Allocator, source: []const u8) ![:0]u8 {
    const result = try compiler.compile(allocator, source, "bounds_elimination.zx");

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);
            std.debug.print("unexpected compile diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

            return error.TestUnexpectedCompileFailure;
        },
        .source => |code| {
            defer allocator.free(code);

            return validateZig(allocator, code);
        },
    }
}

fn compileProject(allocator: std.mem.Allocator, sources: []const compiler.project.Source, entry: []const u8) ![:0]u8 {
    var out_buf: std.Io.Writer.Allocating = .init(allocator);

    defer out_buf.deinit();

    var type_sink: std.Io.Writer.Discarding = .init(&.{});

    const result = try compiler.compileProjectVerified(allocator, .{
        .io = std.testing.io,
        .sources = sources,
        .project = .{ .entry = entry, .root_dir = "/project" },
        .writer = &out_buf.writer,
        .type_output = &type_sink.writer,
    });

    switch (result) {
        .diagnostic => |issue| {
            defer result.deinit(allocator);
            std.debug.print("unexpected project compile diagnostic ({s}): {s}\n", .{ @tagName(issue.code), issue.message });

            return error.TestUnexpectedCompileFailure;
        },
        .source => |code| {
            defer allocator.free(code);

            return validateZig(allocator, code);
        },
    }
}

fn validateZig(allocator: std.mem.Allocator, code: []const u8) ![:0]u8 {
    const zcode = try allocator.allocSentinel(u8, code.len, 0);

    errdefer allocator.free(zcode);
    @memcpy(zcode, code);

    var ast = try std.zig.Ast.parse(allocator, zcode, .{ .mode = .zig });

    defer ast.deinit(allocator);

    if (ast.errors.len != 0) {
        std.debug.print("emitted invalid zig:\n{s}\n", .{zcode});

        return error.TestInvalidEmittedZig;
    }

    return zcode;
}

test "bounds elimination: both conditional ends fit the captured byte slice" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = { raw: u8[], start: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    return finish(in.raw, in.start)
        \\}
        \\
        \\function finish(raw: u8[], start: u64): u64 {
        \\    const end = raw.length == 20 ? 19 : raw.length
        \\
        \\    return loop({ pos: start, valid: true }, {
        \\        while: s => s.valid && s.pos < end,
        \\        next: s => {
        \\            s.valid = raw[s.pos].is_digit
        \\            s.pos += 1
        \\        },
        \\        return: s => s.pos
        \\    })
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);

    var tree = try std.zig.Ast.parse(allocator, code, .{ .mode = .zig });

    defer tree.deinit(allocator);

    var found_loop = false;

    for (0..tree.nodes.len) |i| {
        const node: std.zig.Ast.Node.Index = @fromBackingInt(@intCast(i));

        if (tree.fullWhile(node) == null) continue;

        found_loop = true;

        try std.testing.expect(std.mem.indexOf(u8, tree.getNodeSource(node), ".fromSlice(") == null);
    }

    try std.testing.expect(found_loop);
}

test "bounds elimination: min(n, words.length) loop strips IndexOutOfBounds (vec_sum_i64 pattern)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { words: i64[], n: u64 }
        \\
        \\export type Output = i64
        \\
        \\export default function (in: Input): Output {
        \\    const limit = in.n < in.words.length ? in.n : in.words.length
        \\    const zero: i64 = 0
        \\
        \\    return loop({ i: 0, sum: zero }, {
        \\        while: s => s.i < limit,
        \\        next: s => {
        \\            s.sum += in.words[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: Array.filled(n, 0) with ListUpdate loop and post-loop read strips IndexOutOfBounds (bitset_and/vec_index_write pattern)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { a: u64[], b: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const n = in.a.length < in.b.length ? in.a.length : in.b.length
        \\
        \\    if (n.is_zero) {
        \\        return 0
        \\    }
        \\
        \\    const zero: u64 = 0
        \\    const out: u64[] = Array.filled(n, zero)
        \\
        \\    const res = loop({ i: 0, out }, {
        \\        while: s => s.i < n,
        \\        next: s => {
        \\            s.out[s.i] = in.a[s.i] & in.b[s.i]
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\
        \\    return res[0] + res[n - 1]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: masked loop scalar invariant, returned object field, and dynamic remainder x % n (hashmap pattern)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { keys: u64[], target: u64, start: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.keys.is_empty) {
        \\        return 0
        \\    }
        \\
        \\    const table = { keys: Array.filled(16, in.start) }
        \\    const init_slot = in.start & 15
        \\
        \\    const p = loop({ step: 0, slot: init_slot, found: false }, {
        \\        while: s => !s.found && s.step < 16,
        \\        next: s => {
        \\            if (table.keys[s.slot] == in.target) {
        \\                s.found = true
        \\            } else {
        \\                s.slot = (s.slot + 1) & 15
        \\                s.step += 1
        \\            }
        \\        },
        \\        return: s => ({ slot: s.slot, found: s.found })
        \\    })
        \\
        \\    const rem_idx = in.target % in.keys.length
        \\
        \\    return table.keys[p.slot] + in.keys[rem_idx]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: monotone decreasing s.end induction with c0 < s.end strips IndexOutOfBounds (heapsort pattern)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { xs: u64[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.xs.is_empty) {
        \\        return 0
        \\    }
        \\
        \\    const a = copy(in.xs)
        \\
        \\    return loop({ a, end: in.xs.length, acc: 0 }, {
        \\        while: s => s.end > 1,
        \\        next: s => {
        \\            s.end -= 1
        \\            const c0 = s.end >> 1
        \\
        \\            if (c0 < s.end) {
        \\                const tmp = s.a[c0]
        \\
        \\                s.a[c0] = s.a[s.end]
        \\                s.a[s.end] = tmp
        \\                s.acc += tmp
        \\            }
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: alias-guarded early return and clamped conditional indices into const LUTs (emit_sequences pattern)" {
    const allocator = std.testing.allocator;

    const lut_source =
        \\export const len_extra: u8[] = [
        \\    0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
        \\    3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
        \\]
        \\
        \\export const len_to_slot: u8[] = [
        \\     0,  0,  0,  0,  1,  2,  3,  4,  5,  6,  7,  8,  8,  9,  9, 10,
        \\    10, 11, 11, 12, 12, 12, 12, 13, 13, 13, 13, 14, 14, 14, 14, 15,
        \\    15, 15, 15, 16, 16, 16, 16, 16, 16, 16, 16, 17, 17, 17, 17, 17,
        \\    17, 17, 17, 18, 18, 18, 18, 18, 18, 18, 18, 19, 19, 19, 19, 19,
        \\    19, 19, 19, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20, 20,
        \\    20, 20, 20, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21, 21,
        \\    21, 21, 21, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22, 22,
        \\    22, 22, 22, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23, 23,
        \\    23, 23, 23, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24,
        \\    24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24, 24,
        \\    24, 24, 24, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25,
        \\    25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25, 25,
        \\    25, 25, 25, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26,
        \\    26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26, 26,
        \\    26, 26, 26, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27,
        \\    27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27, 27,
        \\    27, 27, 28
        \\]
    ;

    const main_source =
        \\import { len_extra, len_to_slot } from "./tables.const"
        \\
        \\export type Input = { a: u16[], b: u8[], seqs: u32[] }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const bad = in.a.length < 286 || in.b.length < 286
        \\
        \\    if (bad) {
        \\        return 0
        \\    }
        \\
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < in.seqs.length,
        \\        next: s => {
        \\            const seq = in.seqs[s.i]
        \\            const raw_len = seq & 0xffff
        \\            const litlen = raw_len <= 258 ? raw_len : 258
        \\            const raw_lslot: u64 = len_to_slot[litlen]
        \\            const lslot = raw_lslot < 29 ? raw_lslot : 28
        \\            const lsym = 257 + lslot
        \\            const cw: u64 = in.a[lsym]
        \\            const nb: u64 = in.b[lsym]
        \\            const ex: u64 = len_extra[lslot]
        \\
        \\            s.acc += cw + nb + ex
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
    ;

    const code = try compileProject(allocator, &.{
        .{ .path = "tables.const.zx", .source = lut_source },
        .{ .path = "main.zx", .source = main_source },
    }, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: interprocedural private helpers with uniform static-length call sites strip IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code_slice = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = bool
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const a: u32[] = [1, 2, 3, 4, 5]
        \\    const b: u32[] = [10, 20, 30, 40, 50]
        \\
        \\    if (in) {
        \\        return readPrefix(a)
        \\    }
        \\
        \\    return readPrefix(b)
        \\}
        \\
        \\function readPrefix(xs: u32[]): u32 {
        \\    const head = xs.slice(0, 4)
        \\
        \\    return head[0] + head[3] + xs[4]
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code_slice);

    try std.testing.expect(std.mem.indexOf(u8, code_slice, "IndexOutOfBounds") == null);

    const code_masked = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = { x: u64, flag: bool }
        \\
        \\export type Output = u32
        \\
        \\export default function (in: Input): Output {
        \\    const zero: u32 = 0
        \\    const one: u32 = 1
        \\    const left: u32[] = Array.filled(1024, zero)
        \\    const right: u32[] = Array.filled(1024, one)
        \\
        \\    if (in.flag) {
        \\        return readMasked(left, in.x)
        \\    }
        \\
        \\    return readMasked(right, in.x)
        \\}
        \\
        \\function readMasked(xs: u32[], x: u64): u32 {
        \\    return xs[x & 1023]
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code_masked);

    try std.testing.expect(std.mem.indexOf(u8, code_masked, "IndexOutOfBounds") == null);
}

test "bounds elimination: std:process argv guarded access strips IndexOutOfBounds" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\import process from "std:process"
        \\
        \\export type Input = void
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const argv = process.argv()
        \\
        \\    if (argv.length < 2) {
        \\        return 0
        \\    }
        \\
        \\    return argv[0].bytes.length + argv[1].bytes.length
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: wrapping slice sums reduce full vectors and preserve the scalar tail" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = {
        \\    bytes: u8[],
        \\    halves: u16[],
        \\    words: u32[],
        \\    longs: u64[],
        \\    signed: i32[],
        \\    wide: i64[],
        \\    start: u64
        \\}
        \\
        \\export type Output = {
        \\    bytes: u64,
        \\    halves: u64,
        \\    words: u64,
        \\    longs: u64,
        \\    signed: i64,
        \\    wide: i64
        \\}
        \\
        \\export default function (in: Input): Output {
        \\    const xs = in.bytes
        \\
        \\    const bytes = loop({ j: 0, sum: xs.length }, {
        \\        while: s => s.j < xs.length,
        \\        next: s => {
        \\            const b: u64 = xs[s.j]
        \\            s.sum = s.sum +% b
        \\            s.j += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const halves = loop({ j: 0, sum: 0 }, {
        \\        while: s => s.j < in.halves.length,
        \\        next: s => {
        \\            s.sum = s.sum +% in.halves[s.j]
        \\            s.j += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const words = loop({ j: 0, sum: 0 }, {
        \\        while: s => s.j < in.words.length,
        \\        next: s => {
        \\            s.sum = s.sum +% in.words[s.j]
        \\            s.j += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const longs = loop({ j: in.start, sum: 9 }, {
        \\        while: s => s.j < in.longs.length,
        \\        next: s => {
        \\            s.sum = s.sum +% in.longs[s.j]
        \\            s.j = s.j +% 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const zero: i64 = 0
        \\
        \\    const signed = loop({ j: 0, sum: zero }, {
        \\        while: s => s.j < in.signed.length,
        \\        next: s => {
        \\            const n: i64 = in.signed[s.j]
        \\            s.sum = s.sum +% n
        \\            s.j += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    const wide = loop({ j: 0, sum: zero }, {
        \\        while: s => s.j < in.wide.length,
        \\        next: s => {
        \\            s.sum = s.sum +% in.wide[s.j]
        \\            s.j += 1
        \\        },
        \\        return: s => s.sum
        \\    })
        \\
        \\    return {
        \\        bytes,
        \\        halves,
        \\        words,
        \\        longs,
        \\        signed,
        \\        wide
        \\    }
        \\}
    );

    defer allocator.free(code);

    for ([_][]const u8{
        "stage2_llvm",     "@Vector(16, u8)", "@Vector(8, u16)", "@Vector(4, u32)",
        "@Vector(2, u64)", "@Vector(4, i32)", "@Vector(2, i64)",
    }) |needle| {
        try std.testing.expect(std.mem.indexOf(u8, code, needle) != null);
    }

    try std.testing.expectEqual(@as(usize, 12), std.mem.count(u8, code, "@reduce(.Add"));

    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = code });

    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "runner.zig",
        .data =
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "wrapping sums with full blocks, offsets and remainders" {
        \\    const halves: [4097]u16 = @splat(0xffff);
        \\    const words: [4097]u32 = @splat(0xffffffff);
        \\    const signed: [4097]i32 = @splat(std.math.minInt(i32));
        \\    var bytes: [4098]u8 = @splat(0xff);
        \\    var longs: [4097]u64 = undefined;
        \\    var wide: [4097]i64 = undefined;
        \\
        \\    for (0..longs.len) |i| {
        \\        longs[i] = std.math.maxInt(u64) - @as(u64, @intCast(i));
        \\        wide[i] = if (i % 3 == 0) std.math.minInt(i64) else std.math.maxInt(i64);
        \\    }
        \\
        \\    for ([_]u64{ 0, 1, std.math.maxInt(u64) }) |start| {
        \\        for ([_]usize{ 0, 1, 3, 4, 7, 8, 9, 15, 16, 63, 64, 65, 127, 128, 129, 4097 }) |n| {
        \\            const result = try gen.executeIn(std.testing.allocator, .{
        \\                .bytes = bytes[1..][0..n], .halves = halves[0..n],
        \\                .words = words[0..n], .longs = longs[0..n],
        \\                .signed = signed[0..n], .wide = wide[0..n], .start = start,
        \\            });
        \\
        \\            var byte_sum: u64 = n;
        \\            var long_sum: u64 = 9;
        \\            var wide_sum: i64 = 0;
        \\
        \\            for (0..n) |i| {
        \\                byte_sum +%= bytes[i + 1];
        \\                if (i >= start) long_sum +%= longs[i];
        \\                wide_sum +%= wide[i];
        \\            }
        \\
        \\            try std.testing.expectEqual(byte_sum, result.bytes);
        \\            try std.testing.expectEqual(@as(u64, n) * 0xffff, result.halves);
        \\            try std.testing.expectEqual(@as(u64, n) * 0xffffffff, result.words);
        \\            try std.testing.expectEqual(long_sum, result.longs);
        \\            try std.testing.expectEqual(@as(i64, @intCast(n)) * std.math.minInt(i32), result.signed);
        \\            try std.testing.expectEqual(wide_sum, result.wide);
        \\        }
        \\
        \\        for (&bytes, 0..) |*b, i| b.* = @truncate(i * 37);
        \\    }
        \\}
        ,
    });

    const path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(path);

    const result = try std.process.run(allocator, std.testing.io, .{
        .cwd = .{ .path = path },
        .argv = &.{ "zig", "test", "runner.zig", "-fllvm" },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    if (result.term != .exited or result.term.exited != 0) {
        std.debug.print("generated slice sums failed:\n{s}\n{s}\n", .{ result.stdout, result.stderr });

        return error.ChildProcessFailed;
    }
}

fn countOccurrences(haystack: []const u8, needle: []const u8) usize {
    var count: usize = 0;
    var pos: usize = 0;

    while (std.mem.indexOfPos(u8, haystack, pos, needle)) |idx| {
        count += 1;
        pos = idx + needle.len;
    }

    return count;
}

test "bounds elimination: FixedArray static length strips IndexOutOfBounds under bounded index (DX-78)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { lens: u8[], back: bool }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const width: u64 = in.back ? 10 : 12
        \\    const bins: FixedArray<u64, 16> = FixedArray.filled(0)
        \\
        \\    const counts = loop({ bins, i: 0 }, {
        \\        while: s => s.i < in.lens.length,
        \\        next: s => {
        \\            const bits: u64 = in.lens[s.i]
        \\
        \\            if (bits.is_positive && bits <= 15) {
        \\                s.bins[bits] += 1
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.bins
        \\    })
        \\
        \\    const done = loop({ bits: 1, code: 0, bins: counts }, {
        \\        while: s => s.bits <= width,
        \\        next: s => {
        \\            const count = s.bins[s.bits]
        \\
        \\            s.bins[s.bits] = s.code
        \\            s.code = helperStep(s.code, count)
        \\            s.bits += 1
        \\        },
        \\        return: s => s.bins
        \\    })
        \\
        \\    return done[width]
        \\}
        \\
        \\function helperStep(code: u64, count: u64): u64 {
        \\    return (code + count) << 1
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: element-only loop with if/else and nested loop preserves NonEmpty min length (DX-78)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { freqs: u64[], seqs: u64[], flag: bool }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.freqs.length < 286) {
        \\        return 0
        \\    }
        \\
        \\    const init_freqs = copy(in.freqs)
        \\
        \\    const zeroed = loop({ idx: 0, arr: init_freqs }, {
        \\        while: s => s.idx < 286,
        \\        next: s => {
        \\            s.arr[s.idx] = 0
        \\            s.idx += 1
        \\        },
        \\        return: s => s.arr
        \\    })
        \\
        \\    const counted = loop({ i: 0, freqs: zeroed }, {
        \\        while: s => s.i < in.seqs.length,
        \\        next: s => {
        \\            const seq = in.seqs[s.i]
        \\
        \\            if (seq < 256) {
        \\                s.freqs[seq & 255] += 1
        \\            } else {
        \\                const raw_slot = seq & 31
        \\                const slot = raw_slot < 29 ? raw_slot : 28
        \\
        \\                s.freqs[257 + slot] += 1
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.freqs
        \\    })
        \\
        \\    const updated = loop({ k: 0, arr: counted }, {
        \\        while: s => s.k < 4,
        \\        next: s => {
        \\            if (in.flag) {
        \\                const filled = loop({ i: 0, arr: s.arr }, {
        \\                    while: f => f.i < 256,
        \\                    next: f => {
        \\                        f.arr[f.i] = f.arr[f.i] + 1
        \\                        f.i += 1
        \\                    }
        \\                })
        \\
        \\                s.arr = filled.arr
        \\            } else {
        \\                s.arr[285] = 1
        \\            }
        \\
        \\            s.k += 1
        \\        },
        \\        return: s => s.arr
        \\    })
        \\
        \\    return updated[0] + updated[285]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: same-index dynamic RMW reuses prior bounds check (DX-78)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { arr: u32[], indices: u64[] }
        \\
        \\export type Output = u32[]
        \\
        \\export default function (in: Input): Output {
        \\    const arr = copy(in.arr)
        \\
        \\    return loop({ k: 0, arr }, {
        \\        while: s => s.k < in.indices.length,
        \\        next: s => {
        \\            const i = in.indices[s.k]
        \\
        \\            s.arr[i] += 1
        \\            s.k += 1
        \\        },
        \\        return: s => s.arr
        \\    })
        \\}
    );

    defer allocator.free(code);

    try std.testing.expectEqual(@as(usize, 1), countOccurrences(code, "return error.IndexOutOfBounds"));
    try std.testing.expectEqual(@as(usize, 1), countOccurrences(code, "errReturn(error.IndexOutOfBounds)"));
}

test "bounds elimination: coupled boolean condition proves combined branch upper bound (DX-78)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = {
        \\    totals: u64[],
        \\    back: bool,
        \\    start: u64,
        \\    stride: u64
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.totals.length < 5120) {
        \\        return 0
        \\    }
        \\
        \\    const size: u64 = in.back ? 1024 : 4096
        \\    const totals = copy(in.totals)
        \\
        \\    const out = loop({ i: in.start, totals }, {
        \\        while: f => f.i < size,
        \\        next: f => {
        \\            const slot = in.back ? 4096 + f.i : f.i
        \\
        \\            f.totals[slot] = 1
        \\            f.i += in.stride
        \\        },
        \\        return: f => f.totals
        \\    })
        \\
        \\    return out[0]
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: multi-branch loop state bitmask invariant proves Field(Conditional) reads (DX-78)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = {
        \\    totals: u64[],
        \\    steps: u64[],
        \\    init: u64,
        \\    next_bits: u64,
        \\    w2: u64,
        \\    limit: u64,
        \\    refill: bool
        \\}
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.totals.length < 5120 || in.steps.length < 5120) {
        \\        return 0
        \\    }
        \\
        \\    const i1 = in.init & 4095
        \\    const t1 = in.totals[i1]
        \\
        \\    return loop({
        \\        i1,
        \\        t1,
        \\        steps_left: in.limit,
        \\        acc: 0,
        \\        stop: false
        \\    }, {
        \\        while: f => !f.stop && f.steps_left.is_positive,
        \\        next: f => {
        \\            if (in.refill) {
        \\                f.i1 = in.next_bits & 4095
        \\                f.t1 = in.totals[f.i1]
        \\            }
        \\
        \\            const total = f.t1
        \\            const step = in.steps[f.i1]
        \\
        \\            f.acc += total + step
        \\            f.steps_left -= 1
        \\
        \\            if (total < 128) {
        \\                const w2 = in.w2 >> (total & 63)
        \\                const i2 = w2 & 4095
        \\                const t2 = in.totals[i2]
        \\
        \\                f.i1 = i2
        \\                f.t1 = t2
        \\
        \\                if (t2 < 128) {
        \\                    const w3 = w2 >> (t2 & 63)
        \\
        \\                    f.i1 = w3 & 4095
        \\                    f.t1 = in.totals[f.i1]
        \\                }
        \\            } else if (total == 255) {
        \\                f.stop = true
        \\            } else {
        \\                const next_bits = in.w2 >> 8
        \\
        \\                f.i1 = next_bits & 4095
        \\                f.t1 = in.totals[f.i1]
        \\            }
        \\        },
        \\        return: f => f.acc
        \\    })
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

fn runGeneratedTest(allocator: std.mem.Allocator, code: []const u8, runner_source: []const u8) !void {
    var tmp = std.testing.tmpDir(.{});

    defer tmp.cleanup();

    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "gen.zig", .data = code });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "runner.zig", .data = runner_source });

    const path = try tmp.dir.realPathFileAlloc(std.testing.io, ".", allocator);

    defer allocator.free(path);

    const result = try std.process.run(allocator, std.testing.io, .{
        .cwd = .{ .path = path },
        .argv = &.{ "zig", "test", "runner.zig" },
        .timeout = .{ .duration = .{ .raw = .fromSeconds(60), .clock = .awake } },
    });

    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    if (result.term != .exited or result.term.exited != 0) {
        std.debug.print("generated bounds elimination test failed:\n{s}\n{s}\n", .{ result.stdout, result.stderr });

        return error.ChildProcessFailed;
    }
}

test "bounds elimination: repeated runtime Vec indexing reuses single zx.vec.get bounds check" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { seed: u8, i: u64 }
        \\
        \\export type Output = u8
        \\
        \\export default function (in: Input): Output {
        \\    const v: Vec<u8, 16> = Vec.splat(in.seed)
        \\    const a = v[in.i]
        \\    const b = v[in.i]
        \\
        \\    return a +% b
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "@as([16]u8,") != null);
    try std.testing.expectEqual(@as(usize, 1), countOccurrences(code, "zx.vec.get("));
    try runGeneratedTest(allocator, code,
        \\const std = @import("std");
        \\const gen = @import("gen.zig");
        \\
        \\test "repeated runtime vec indexing succeeds in bounds and throws on OOB" {
        \\    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        \\    defer arena.deinit();
        \\    const alloc = arena.allocator();
        \\
        \\    try std.testing.expectEqual(@as(u8, 20), try gen.executeIn(alloc, .{
        \\        .seed = 10,
        \\        .i = 5,
        \\    }));
        \\    try std.testing.expectError(error.IndexOutOfBounds, gen.executeIn(alloc, .{
        \\        .seed = 10,
        \\        .i = 16,
        \\    }));
        \\}
    );
}

test "bounds elimination: loop-preserved StaticLength helper chain strips IndexOutOfBounds (nbody pattern)" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const b0 = initVec(in)
        \\    const e0 = energySum(b0)
        \\
        \\    const stepped = loop({ step: 0, b: b0 }, {
        \\        while: s => s.step < 3,
        \\        next: s => {
        \\            s.b = advanceVec(s.b, 2)
        \\            s.step += 1
        \\        },
        \\        return: s => s.b
        \\    })
        \\
        \\    return e0 + energySum(stepped)
        \\}
        \\
        \\function initVec(seed: u64): u64[] {
        \\    const raw: u64[] = [seed, seed + 1, seed + 2, seed + 3, seed + 4]
        \\
        \\    return raw.with(0, raw[0] + raw[4])
        \\}
        \\
        \\function energySum(b: u64[]): u64 {
        \\    return loop({ i: 0, acc: 0 }, {
        \\        while: s => s.i < 5,
        \\        next: s => {
        \\            const bi = b[s.i]
        \\
        \\            s.acc += loop({ j: s.i + 1, sum: bi }, {
        \\                while: p => p.j < 5,
        \\                next: p => {
        \\                    p.sum += b[p.j]
        \\                    p.j += 1
        \\                },
        \\                return: p => p.sum
        \\            })
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        \\
        \\function advanceVec(b_in: u64[], delta: u64): u64[] {
        \\    const stepped = loop({ i: 0, j: 1, b: b_in }, {
        \\        while: s => s.i < 5,
        \\        next: s => {
        \\            if (s.j < 5) {
        \\                s.b[s.i] = s.b[s.i] + delta
        \\                s.b[s.j] = s.b[s.j] + delta
        \\                s.j += 1
        \\            } else {
        \\                s.i += 1
        \\                s.j = s.i + 1
        \\            }
        \\        },
        \\        return: s => s.b
        \\    })
        \\
        \\    return loop({ k: 0, b: stepped }, {
        \\        while: s => s.k < 5,
        \\        next: s => {
        \\            s.b[s.k] = s.b[s.k] + 1
        \\            s.k += 1
        \\        },
        \\        return: s => s.b
        \\    })
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: guarded slice window at + plen <= arr.length across helper strips IndexOutOfBounds (wire_varint_codec pattern)" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Input = { wire: u8[], at: u64, plen: u64 }
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    if (in.at + in.plen > in.wire.length) {
        \\        return 0
        \\    } else {
        \\        return sliceDigest(in.wire, in.at, in.plen)
        \\    }
        \\}
        \\
        \\function sliceDigest(wire: u8[], at: u64, plen: u64): u64 {
        \\    if (plen.is_zero) {
        \\        return 0
        \\    }
        \\
        \\    const b0: u64 = wire[at]
        \\    const b1: u64 = wire[(at + plen) - 1]
        \\
        \\    return b0 ^ (b1 << 8)
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: decreasing s.end loop invariant with scaled c0 and s.a[0] strips IndexOutOfBounds (heapsort pattern)" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = u64
        \\
        \\export type Output = u64
        \\
        \\export default function (in: Input): Output {
        \\    const zero: i64 = 0
        \\    const a: i64[] = Array.filled(in, zero)
        \\
        \\    const filled = loop({ i: 0, a }, {
        \\        while: s => s.i < in,
        \\        next: s => {
        \\            s.a[s.i] = s.i.try_i64.or_zero
        \\            s.i += 1
        \\        },
        \\        return: s => s.a
        \\    })
        \\
        \\    const sorted = loop({
        \\        phase: 0,
        \\        idx: in / 2,
        \\        end: in,
        \\        root: 0,
        \\        sifting: false,
        \\        a: filled
        \\    }, {
        \\        while: s => s.phase < 2,
        \\        next: s => {
        \\            if (s.sifting) {
        \\                const c0 = 2 * s.root + 1
        \\
        \\                if (c0 >= s.end) {
        \\                    s.sifting = false
        \\                } else {
        \\                    const c1 = c0 + 1
        \\                    const child = (c1 < s.end && s.a[c0] < s.a[c1]) ? c1 : c0
        \\                    const ar = s.a[s.root]
        \\                    const ac = s.a[child]
        \\
        \\                    if (ar >= ac) {
        \\                        s.sifting = false
        \\                    } else {
        \\                        s.a[s.root] = ac
        \\                        s.a[child] = ar
        \\                        s.root = child
        \\                    }
        \\                }
        \\            } else if (s.phase == 0) {
        \\                if (s.idx.is_positive) {
        \\                    const next_idx = s.idx - 1
        \\
        \\                    s.idx = next_idx
        \\                    s.root = next_idx
        \\                    s.sifting = true
        \\                } else {
        \\                    s.phase = 1
        \\                }
        \\            } else if (s.end > 1) {
        \\                const next_end = s.end - 1
        \\                const t0 = s.a[0]
        \\
        \\                s.a[0] = s.a[next_end]
        \\                s.a[next_end] = t0
        \\                s.end = next_end
        \\                s.root = 0
        \\                s.sifting = true
        \\            } else {
        \\                s.phase = 2
        \\            }
        \\        },
        \\        return: s => s.a
        \\    })
        \\
        \\    return loop({ i: 0, h: 0, sorted }, {
        \\        while: s => s.i < s.sorted.length,
        \\        next: s => {
        \\            s.h += s.sorted[s.i].abs
        \\            s.i += 1
        \\        },
        \\        return: s => s.h
        \\    })
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);
}

test "bounds elimination: entry_measure steps through ListUpdate into sequential double-update helper on 5-element list" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Body = { x: f64, y: f64, vx: f64, vy: f64, mass: f64 }
        \\
        \\export type Input = f64
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    const b0 = initBodies(in)
        \\
        \\    const stepped = loop({ step: 0, b: b0 }, {
        \\        while: s => s.step < 3,
        \\        next: s => {
        \\            s.b = advanceBodies(s.b, 0.01)
        \\            s.step += 1
        \\        },
        \\        return: s => s.b
        \\    })
        \\
        \\    return stepped[0].x + stepped[4].y
        \\}
        \\
        \\function initBodies(seed: f64): Body[] {
        \\    const raw: Body[] = [
        \\        { x: seed, y: 0.0, vx: 0.0, vy: 0.0, mass: 1.0 },
        \\        { x: 1.0, y: 0.0, vx: 0.0, vy: 0.1, mass: 0.5 },
        \\        { x: 2.0, y: 0.0, vx: 0.0, vy: 0.2, mass: 0.25 },
        \\        { x: 3.0, y: 0.0, vx: 0.0, vy: 0.3, mass: 0.125 },
        \\        { x: 4.0, y: 0.0, vx: 0.0, vy: 0.4, mass: 0.0625 }
        \\    ]
        \\
        \\    return raw.with(0, { ...raw[0], vx: raw[0].vx - raw[1].vx })
        \\}
        \\
        \\function advanceBodies(b_in: Body[], dt: f64): Body[] {
        \\    const after_vel = loop({ i: 0, j: 1, b: b_in }, {
        \\        while: s => s.i < 5,
        \\        next: s => {
        \\            if (s.j < 5) {
        \\                const dx = s.b[s.i].x - s.b[s.j].x
        \\                const dy = s.b[s.i].y - s.b[s.j].y
        \\                const mag = (dx * dx + dy * dy + 1.0) * dt
        \\
        \\                s.b[s.i].vx -= dx * s.b[s.j].mass * mag
        \\                s.b[s.i].vy -= dy * s.b[s.j].mass * mag
        \\                s.b[s.j].vx += dx * s.b[s.i].mass * mag
        \\                s.b[s.j].vy += dy * s.b[s.i].mass * mag
        \\                s.j += 1
        \\            } else {
        \\                s.i += 1
        \\                s.j = s.i + 1
        \\            }
        \\        },
        \\        return: s => s.b
        \\    })
        \\
        \\    return loop({ k: 0, b: after_vel }, {
        \\        while: s => s.k < 5,
        \\        next: s => {
        \\            s.b[s.k].x += dt * s.b[s.k].vx
        \\            s.b[s.k].y += dt * s.b[s.k].vy
        \\            s.k += 1
        \\        },
        \\        return: s => s.b
        \\    })
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "error.IndexOutOfBounds") == null);
}

test "bounds elimination: pure non-allocating u8[] leaf helper emits inline fn" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Input = { cap: u64, steps: u64[] }
        \\
        \\export type Output = u8[]
        \\
        \\export default function (in: Input): Output {
        \\    const init: u8[] = Array.withCapacity(in.cap)
        \\
        \\    return loop({ i: 0, out: init }, {
        \\        while: s => s.i < in.steps.length,
        \\        next: s => {
        \\            const step = in.steps[s.i]
        \\
        \\            if ((step & 1).is_zero) {
        \\                s.out = appendShort(s.out, step)
        \\            } else {
        \\                s.out = appendShort(s.out, step >> 1)
        \\            }
        \\
        \\            s.i += 1
        \\        },
        \\        return: s => s.out
        \\    })
        \\}
        \\
        \\function appendShort(out: u8[], step: u64): u8[] {
        \\    const count = (step >> 40) & 255
        \\    const run = (step >> 48) & 255
        \\    const prefix = count.is_positive ? out.appendAssumeCapacity(step.trunc_u8) : out
        \\
        \\    if (count == 2) {
        \\        return prefix.appendAssumeCapacity((step >> 8).trunc_u8)
        \\    }
        \\
        \\    if (run.is_zero) {
        \\        return prefix
        \\    }
        \\
        \\    const pos = prefix.length
        \\    const dist = (step >> 16) & 65535
        \\
        \\    if (dist > pos || dist.is_zero) {
        \\        return prefix
        \\    }
        \\
        \\    const b0 = prefix[pos - dist]
        \\    const step1 = prefix.appendAssumeCapacity(b0)
        \\    const b1 = step1[(pos + 1) - dist]
        \\    const step2 = step1.appendAssumeCapacity(b1)
        \\    const b2 = step2[(pos + 2) - dist]
        \\    const full = step2.appendAssumeCapacity(b2)
        \\    const take = run < 3 ? run : 3
        \\
        \\    return full.assumeCapacitySlice(pos + take)
        \\}
    );

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "inline fn ") != null);
}

test "bounds elimination: single-use in-loop updatesContainer helper with non-static list literal emits zero zx.duplicate in loop" {
    const allocator = std.testing.allocator;

    const code = try compileZx(allocator,
        \\export type Point = { x: f64, y: f64 }
        \\
        \\export type Input = { a: f64, b: f64 }
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    const init: Point[] = [
        \\        { x: in.a, y: 1.0 },
        \\        { x: in.b, y: 2.0 },
        \\        { x: in.a + in.b, y: 3.0 }
        \\    ]
        \\
        \\    const done = loop({ step: 0, pts: init }, {
        \\        while: s => s.step < 4,
        \\        next: s => {
        \\            s.pts = stepPoints(s.pts, 0.25)
        \\            s.step += 1
        \\        },
        \\        return: s => s.pts
        \\    })
        \\
        \\    return done[0].x + done[2].x
        \\}
        \\
        \\function stepPoints(pts_in: Point[], dt: f64): Point[] {
        \\    return loop({ i: 0, pts: pts_in }, {
        \\        while: s => s.i < 3,
        \\        next: s => {
        \\            s.pts[s.i].x += dt * s.pts[s.i].y
        \\            s.pts[s.i].y += dt * 0.5
        \\            s.i += 1
        \\        },
        \\        return: s => s.pts
        \\    })
        \\}
    );

    defer allocator.free(code);

    var tree = try std.zig.Ast.parse(allocator, code, .{ .mode = .zig });

    defer tree.deinit(allocator);

    var found_loop = false;

    for (0..tree.nodes.len) |i| {
        const node: std.zig.Ast.Node.Index = @fromBackingInt(@intCast(i));

        if (tree.fullWhile(node) == null) continue;

        found_loop = true;

        try std.testing.expect(std.mem.indexOf(u8, tree.getNodeSource(node), "zx.duplicate") == null);
    }

    try std.testing.expect(found_loop);
}

test "bounds elimination: nbody scalar entry calling helper for 5-element struct list read before nested update loops emits zero IndexOutOfBounds and zero duplicate or cap checks in executeIn" {
    const allocator = std.testing.allocator;

    const code = try compileProject(allocator, &.{.{
        .path = "main.zx",
        .source =
        \\export type Body = { x: f64, y: f64, vx: f64, vy: f64, mass: f64 }
        \\
        \\export type Input = f64
        \\
        \\export type Output = f64
        \\
        \\export default function (in: Input): Output {
        \\    const b0 = initBodies(in)
        \\    const e0 = energy(b0)
        \\
        \\    const stepped = loop({ step: 0, b: b0 }, {
        \\        while: s => s.step < 3,
        \\        next: s => {
        \\            const after_vel = loop({ i: 0, j: 1, b: s.b }, {
        \\                while: p => p.i < 5,
        \\                next: p => {
        \\                    if (p.j < 5) {
        \\                        const dx = p.b[p.i].x - p.b[p.j].x
        \\                        const dy = p.b[p.i].y - p.b[p.j].y
        \\                        const mag = (dx * dx + dy * dy + 1.0) * 0.01
        \\
        \\                        p.b[p.i].vx -= dx * p.b[p.j].mass * mag
        \\                        p.b[p.i].vy -= dy * p.b[p.j].mass * mag
        \\                        p.b[p.j].vx += dx * p.b[p.i].mass * mag
        \\                        p.b[p.j].vy += dy * p.b[p.i].mass * mag
        \\                        p.j += 1
        \\                    } else {
        \\                        p.i += 1
        \\                        p.j = p.i + 1
        \\                    }
        \\                },
        \\                return: p => p.b
        \\            })
        \\
        \\            s.b = loop({ k: 0, b: after_vel }, {
        \\                while: q => q.k < 5,
        \\                next: q => {
        \\                    q.b[q.k].x += 0.01 * q.b[q.k].vx
        \\                    q.b[q.k].y += 0.01 * q.b[q.k].vy
        \\                    q.k += 1
        \\                },
        \\                return: q => q.b
        \\            })
        \\            s.step += 1
        \\        },
        \\        return: s => s.b
        \\    })
        \\
        \\    return e0 + energy(stepped)
        \\}
        \\
        \\function initBodies(seed: f64): Body[] {
        \\    const raw: Body[] = [
        \\        { x: seed, y: 0.0, vx: 0.0, vy: 0.0, mass: 1.0 },
        \\        { x: 1.0, y: 0.0, vx: 0.0, vy: 0.1, mass: 0.5 },
        \\        { x: 2.0, y: 0.0, vx: 0.0, vy: 0.2, mass: 0.25 },
        \\        { x: 3.0, y: 0.0, vx: 0.0, vy: 0.3, mass: 0.125 },
        \\        { x: 4.0, y: 0.0, vx: 0.0, vy: 0.4, mass: 0.0625 }
        \\    ]
        \\
        \\    return raw.with(0, { ...raw[0], vx: raw[0].vx - raw[1].vx })
        \\}
        \\
        \\function energy(b: Body[]): f64 {
        \\    return loop({ i: 0, acc: 0.0 }, {
        \\        while: s => s.i < 5,
        \\        next: s => {
        \\            s.acc += b[s.i].x + b[s.i].vx
        \\            s.i += 1
        \\        },
        \\        return: s => s.acc
        \\    })
        \\}
        ,
    }}, "main.zx");

    defer allocator.free(code);

    try std.testing.expect(std.mem.indexOf(u8, code, "IndexOutOfBounds") == null);

    var tree = try std.zig.Ast.parse(allocator, code, .{ .mode = .zig });

    defer tree.deinit(allocator);

    const exec_src = for (tree.rootDecls()) |decl| {
        if (tree.nodeTag(decl) != .fn_decl) continue;

        var buffer: [1]std.zig.Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, decl).?;

        if (proto.name_token) |name| {
            if (std.mem.eql(u8, tree.tokenSlice(name), "executeIn")) {
                break tree.getNodeSource(decl);
            }
        }
    } else return error.MissingExecuteIn;

    try std.testing.expect(std.mem.indexOf(u8, exec_src, "zx.duplicate") == null);
    try std.testing.expect(std.mem.indexOf(u8, exec_src, ".cap != 0") == null);
}
