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
